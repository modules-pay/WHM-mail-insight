package MailInsight::Alerts;

# Mail Insight - detecção de abuso e alertas por e-mail ao admin
#
# Tipos: hourly_limit, daily_limit, spike, fail_rate, multi_ip, new_script, auto_suspended, rbl_listed
# Cada (conta + tipo) respeita um intervalo mínimo (alert_cooldown) para não repetir.
# Os alertas novos de uma rodada vão em um único e-mail.

use strict;
use utf8;
use warnings;

use POSIX ();
use Sys::Hostname ();
use MailInsight ();
use MailInsight::DB ();
use MailInsight::Settings ();
use MailInsight::Util ();
use MailInsight::Actions ();
use MailInsight::UI::Lang ();

sub _t   { return MailInsight::UI::Lang::t(@_) }
sub _num { my ($v) = @_; my $s = sprintf( '%.1f', $v ); $s =~ tr/./,/ if MailInsight::UI::Lang::code() ne 'en'; return $s }

sub detect {
    my (%opt) = @_;
    my $now = $opt{now} || time;
    my $dbh = MailInsight::DB::dbh();
    MailInsight::UI::Lang::init( MailInsight::Settings::get( 'language', 'pt_BR' ) );
    my @new;

    my $add = sub {
        my ( $user, $type, $sev, $msg, $force, $cool_secs ) = @_;
        if ( !$force ) {
            my $cool = MailInsight::Settings::get_int( 'alert_cooldown', 60 );
            $cool = 5 if $cool < 5;
            $cool_secs ||= $cool * 60;
            my ($dup) = $dbh->selectrow_array( 'SELECT 1 FROM alerts WHERE cpuser = ? AND type = ? AND ts >= ? LIMIT 1',
                undef, $user, $type, $now - $cool_secs );
            return if $dup;
        }
        $dbh->do( 'INSERT INTO alerts (ts, cpuser, type, severity, message) VALUES (?, ?, ?, ?, ?)', undef, $now, $user, $type, $sev, $msg );
        push @new, { id => $dbh->sqlite_last_insert_rowid, ts => $now, cpuser => $user, type => $type, severity => $sev, message => $msg };
    };

    my $count_since = sub {
        my ($secs) = @_;
        return { map { $_->[0] => $_->[1] } @{ $dbh->selectall_arrayref(
            'SELECT cpuser, COUNT(*) FROM deliveries WHERE ts >= ? AND cpuser IS NOT NULL GROUP BY cpuser', undef, $now - $secs ) } };
    };
    my $hour = $count_since->(3600);

    # Suspensão automática
    if ( MailInsight::Settings::get_bool('auto_suspend') ) {
        my $limit = MailInsight::Settings::get_int( 'auto_suspend_hourly', 1000 );
        my %white = map { s/^\s+|\s+$//gr => 1 } split /,/, MailInsight::Settings::get('auto_suspend_whitelist');
        for my $u ( sort keys %$hour ) {
            next if $limit <= 0 || $hour->{$u} < $limit || $white{$u} || MailInsight::Actions::outgoing_status($u) ne 'active';
            my $r = MailInsight::Actions::outgoing( 'suspend', $u, 'auto' );
            $add->( $u, 'auto_suspended', 'critical',
                _t( 'alert_msg_auto_suspended', user => $u, n => $hour->{$u}, limit => $limit ) . ( $r->{ok} ? '' : ' (' . _t('error') . ": $r->{error})" ), 1 );
        }
    }

    # Limite por hora
    my $hl = MailInsight::Settings::get_int( 'alert_hourly_limit', 500 );
    if ( $hl > 0 ) {
        for my $u ( sort keys %$hour ) {
            $add->( $u, 'hourly_limit', 'warning', _t( 'alert_msg_hourly', user => $u, n => $hour->{$u}, limit => $hl ) ) if $hour->{$u} >= $hl;
        }
    }

    # Limite por dia
    my $dl = MailInsight::Settings::get_int( 'alert_daily_limit', 3000 );
    if ( $dl > 0 ) {
        my $day = $count_since->(86400);
        for my $u ( sort keys %$day ) {
            $add->( $u, 'daily_limit', 'warning', _t( 'alert_msg_daily', user => $u, n => $day->{$u}, limit => $dl ) ) if $day->{$u} >= $dl;
        }
    }

    # Pico
    my $factor = MailInsight::Settings::get_int( 'alert_spike_factor', 5 );
    $factor = 2 if $factor < 2;
    my $smin = MailInsight::Settings::get_int( 'alert_spike_min', 100 );
    my $h0   = int( $now / 3600 ) * 3600;
    my $sth  = $dbh->prepare(q{SELECT SUM(delivered + failed + deferred) FROM agg_hourly
        WHERE dim = 'all' AND cpuser = ? AND bucket >= ? AND bucket < ?});
    for my $u ( sort keys %$hour ) {
        next if $hour->{$u} < $smin;
        $sth->execute( $u, $h0 - 7 * 86400, $h0 - 3600 );
        my ($sum) = $sth->fetchrow_array;
        $sth->finish;
        my $avg = ( $sum || 0 ) / 168;
        $avg = 1 if $avg < 1;
        if ( $hour->{$u} >= $avg * $factor ) {
            $add->( $u, 'spike', 'warning',
                _t( 'alert_msg_spike', user => $u, n => $hour->{$u}, x => _num( $hour->{$u} / $avg ), avg => _num($avg) ) );
        }
    }

    # Taxa de falha (24 h)
    my $rate = MailInsight::Settings::get_int( 'alert_fail_rate', 30 );
    my $fmin = MailInsight::Settings::get_int( 'alert_fail_min', 50 );
    if ( $rate > 0 ) {
        my $res = $dbh->selectall_arrayref( q{SELECT cpuser, SUM(status = 'failed'), SUM(status IN ('delivered','failed'))
            FROM deliveries WHERE ts >= ? AND cpuser IS NOT NULL GROUP BY cpuser}, undef, $now - 86400 );
        for my $r (@$res) {
            my ( $u, $f, $t ) = @$r;
            next if !$t || $t < $fmin || $f * 100 / $t < $rate;
            $add->( $u, 'fail_rate', 'warning', _t( 'alert_msg_fail_rate', user => $u, pct => _num( $f * 100 / $t ), f => $f, t => $t ) );
        }
    }

    # Caixa autenticando de vários IPs (1 h)
    my $nip = MailInsight::Settings::get_int( 'alert_multi_ip', 5 );
    if ( $nip > 0 ) {
        my $res = $dbh->selectall_arrayref( q{SELECT cpuser, mailbox, COUNT(DISTINCT client_ip) AS ips FROM messages
            WHERE source = 'smtp_auth' AND ts >= ? AND client_ip IS NOT NULL
            GROUP BY cpuser, mailbox HAVING ips >= CAST(? AS INTEGER)}, undef, $now - 3600, $nip );
        for my $r (@$res) {
            $add->( $r->[0], "multi_ip:$r->[1]", 'critical', _t( 'alert_msg_multi_ip', user => $r->[0], mailbox => $r->[1], n => $r->[2] ) );
        }
    }

    # Script novo
    my $smn = MailInsight::Settings::get_int( 'alert_new_script_min', 20 );
    if ( $smn > 0 ) {
        my $res = $dbh->selectall_arrayref( q{SELECT cpuser, dim_value, delivered + failed + deferred FROM totals
            WHERE dim = 'script' AND first_ts >= ? AND delivered + failed + deferred >= CAST(? AS INTEGER)}, undef, $now - 3600, $smn );
        for my $r (@$res) {
            $add->( $r->[0], "new_script:$r->[1]", 'warning', _t( 'alert_msg_new_script', user => $r->[0], path => $r->[1], n => $r->[2] ) );
        }
    }

    # E-mails descartados pelo próprio cPanel (limite de envios ou de falhas por hora)
    if ( MailInsight::Settings::get( 'alert_limit_blocked', '1' ) eq '1' ) {
        my $res = $dbh->selectall_arrayref( q{SELECT cpuser, COUNT(*), MAX(error) FROM deliveries
            WHERE status = 'discarded' AND ts >= ? AND cpuser IS NOT NULL GROUP BY cpuser}, undef, $now - 3600 );
        for my $r (@$res) {
            my ( $u, $n, $err ) = @$r;
            my ($dom) = ( $err // '' ) =~ /Domain (\S+) has exceeded/;
            $add->( $u, 'limit_blocked', 'warning',
                _t( 'alert_msg_limit_blocked', user => $u, n => $n, domain => $dom // $u, reason => substr( $err // '', 0, 140 ) ) );
        }
    }

    # Destinatário com domínio provavelmente digitado errado (1 alerta por endereço a cada 24 h)
    if ( MailInsight::Settings::get( 'alert_typo_domain', '1' ) eq '1' ) {
        require MailInsight::Typo;
        my $res = $dbh->selectall_arrayref( q{SELECT cpuser, recipient, rcpt_domain, COUNT(*) FROM deliveries
            WHERE status = 'failed' AND ts >= ? AND cpuser IS NOT NULL AND rcpt_domain IS NOT NULL
            GROUP BY cpuser, recipient, rcpt_domain}, undef, $now - 3600 );
        for my $r (@$res) {
            my ( $u, $rcpt, $dom, $n ) = @$r;
            my $sug = MailInsight::Typo::suggest($dom) or next;
            ( my $fixed = $rcpt ) =~ s/\@[^@]+\z/\@$sug/;
            $add->( $u, "typo_domain:$rcpt", 'warning',
                _t( 'alert_msg_typo_domain', user => $u, rcpt => $rcpt, fixed => $fixed, n => $n ), 0, 86400 );
        }
    }

    # Destinatários bloqueados automaticamente na última hora (1 alerta por conta)
    if ( MailInsight::Settings::get( 'alert_recipient_blocked', '1' ) eq '1' ) {
        my $res = $dbh->selectall_arrayref( q{SELECT cpuser, GROUP_CONCAT(recipient, ', '), COUNT(*) FROM blocked_recipients
            WHERE status = 'blocked' AND source = 'auto' AND blocked_at >= ? AND cpuser IS NOT NULL GROUP BY cpuser}, undef, $now - 3600 );
        for my $r (@$res) {
            $add->( $r->[0], 'recipient_blocked', 'warning', _t( 'alert_msg_recipient_blocked', user => $r->[0], n => $r->[2], list => substr( $r->[1], 0, 300 ) ) );
        }
    }

    if ( @new && !$opt{no_email} && send_email( \@new ) ) {
        $dbh->do( 'UPDATE alerts SET emailed = 1 WHERE id IN (' . join( ',', map { int $_->{id} } @new ) . ')' );
    }
    return \@new;
}

# Alerta vindo de outra parte (ex.: reputação)
sub external {
    my ( $type, $sev, $msg, $user ) = @_;
    my $dbh = MailInsight::DB::dbh();
    $dbh->do( 'INSERT INTO alerts (ts, cpuser, type, severity, message) VALUES (?, ?, ?, ?, ?)', undef, time, $user, $type, $sev, $msg );
    return { id => $dbh->sqlite_last_insert_rowid, ts => time, cpuser => $user, type => $type, severity => $sev, message => $msg };
}

sub base_type { return ( split /:/, $_[0], 2 )[0] }

sub recipient {
    my $to = MailInsight::Settings::get('alert_email');
    $to =~ s/^\s+|\s+$//g;
    return $to if $to ne '';
    for my $l ( MailInsight::Util::read_lines('/etc/wwwacct.conf') ) {
        return $1 if $l =~ /\ACONTACTEMAIL\s+(\S+)/;
    }
    return 'root';
}

sub send_email {
    my ($alerts) = @_;
    return 0 if !@$alerts;
    my $to       = recipient();
    my $host     = Sys::Hostname::hostname() || 'localhost';
    my $critical = grep { $_->{severity} eq 'critical' } @$alerts;

    my $subject = _t( 'mail_subject', n => scalar @$alerts, host => $host );
    $subject = '[' . _t('severity_critical') . "] $subject" if $critical;

    my $body = _t( 'mail_intro', host => $host ) . "\n\n";
    for my $a (@$alerts) {
        $body .= '• [' . _t( 'severity_' . $a->{severity} ) . '] ' . POSIX::strftime( '%d/%m/%Y %H:%M', localtime $a->{ts} ) . " — $a->{message}\n";
    }
    $body .= "\n" . _t( 'mail_footer', url => "https://$host:2087/" ) . "\n";

    require Encode;
    require MIME::Base64;
    my $subj_enc = '=?UTF-8?B?' . MIME::Base64::encode_base64( Encode::encode( 'UTF-8', $subject ), '' ) . '?=';
    my $msg = join( "\r\n",
        "From: Mail Insight <root\@$host>",
        "To: $to",
        "Subject: $subj_enc",
        'MIME-Version: 1.0',
        'Content-Type: text/plain; charset=UTF-8',
        'Content-Transfer-Encoding: 8bit',
        'X-Mailer: MailInsight',
        '', '' ) . ( $body =~ s/\n/\r\n/gr );

    my $r = MailInsight::Util::run( [ $MailInsight::SENDMAIL, '-t', '-i' ], $msg, 30 );
    return $r->{code} == 0 ? 1 : 0;
}

1;
