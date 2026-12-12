package MailInsight::Blocklist;

# Mail Insight - bloqueio automático de destinatários
#
# Um destinatário é bloqueado quando:
#  - teve N falhas DEFINITIVAS (endereço/domínio inexistente) dentro da janela, ou
#  - o domínio parece digitado errado (gmail.con) e o envio falhou (opção block_typo_immediate).
# Falhas por política (SPF, spam, 5.7.x) NÃO contam: não são culpa do endereço.
#
# A lista vai para /etc/mailinsight/blocked_recipients, lida por um router do Exim
# (ver MailInsight::Exim), que recusa o envio antes de qualquer tentativa de entrega.
# Assim a mensagem não entra na fila e não conta para o limite de falhas do cPanel.

use strict;
use utf8;
use warnings;

use File::Basename ();
use MailInsight::DB ();
use MailInsight::Settings ();
use MailInsight::Util ();
use MailInsight::Typo ();

our $FILE = $ENV{MI_BLOCK_FILE} || '/etc/mailinsight/blocked_recipients';

my $HARD = qr{
      Unrouteable\s+(?:address|mail\s+domain)
    | all\s+(?:relevant\s+)?MX\s+records\s+point\s+to\s+non-existent\s+hosts
    | domain\s+(?:name\s+)?(?:does\s+not\s+exist|not\s+found)
    | \b5\.1\.[0-3]\b | \b5\.4\.4\b
    | no\s+such\s+(?:user|mailbox|domain|recipient|address)
    | user\s+unknown | unknown\s+(?:user|recipient|address)
    | does\s+not\s+exist | doesn't\s+exist
    | mailbox\s+(?:unavailable|not\s+found|does\s+not\s+exist)
    | invalid\s+(?:recipient|mailbox|address)
    | account\s+(?:has\s+been\s+)?disabled | account\s+is\s+disabled
}xi;

my $POLICY = qr{\b5\.7\.\d|spam|SPF|DMARC|DKIM|policy|blacklist|blocklist|reputation|rate\s*limit}i;

sub is_hard_failure {
    my ($err) = @_;
    return 0 if !defined $err || $err eq '';
    return 0 if $err =~ $POLICY;
    return $err =~ $HARD ? 1 : 0;
}

sub valid_address { return defined $_[0] && $_[0] =~ /\A[^\s\@:"<>]+\@[a-z0-9.\-]+\.[a-z]{2,}\z/i ? 1 : 0 }

# Avalia as falhas recentes e bloqueia/expira endereços. Retorna os bloqueios novos.
sub update {
    my (%opt) = @_;
    return [] if !MailInsight::Settings::get_bool('block_enabled') && !$opt{force};
    my $dbh       = MailInsight::DB::dbh();
    my $now       = $opt{now} || time;
    my $threshold = MailInsight::Settings::get_int( 'block_threshold', 3 );
    $threshold = 1 if $threshold < 1;
    my $window = MailInsight::Settings::get_int( 'block_window_days', 7 ) * 86400;
    $window = 86400 if $window < 86400;
    my $days   = MailInsight::Settings::get_int( 'block_days', 30 );
    my $typo_now = MailInsight::Settings::get_bool('block_typo_immediate');

    my $accounts = $opt{accounts};
    if ( !$accounts ) { require MailInsight::Collector::Accounts; $accounts = MailInsight::Collector::Accounts->new; }

    my %state = map { $_->[0] => { status => $_->[1], unblocked_at => $_->[2] } }
      @{ $dbh->selectall_arrayref('SELECT recipient, status, unblocked_at FROM blocked_recipients') };

    my $rows = $dbh->selectall_arrayref( q{SELECT recipient, rcpt_domain, cpuser, ts, error FROM deliveries
        WHERE status = 'failed' AND ts >= ? AND recipient LIKE '%@%' ORDER BY ts}, undef, $now - $window );

    my %agg;
    for my $r (@$rows) {
        my ( $rcpt, $dom, $user, $ts, $err ) = @$r;
        next if !valid_address($rcpt);
        my $st = $state{$rcpt};
        next if $st && $st->{status} eq 'blocked';
        next if $st && $st->{unblocked_at} && $ts <= $st->{unblocked_at};    # só conta falhas depois do desbloqueio
        my $a = $agg{$rcpt} //= { hard => 0, typo => 0, user => $user, last => 0, err => '' };
        $a->{hard}++ if is_hard_failure($err);
        $a->{typo}++ if MailInsight::Typo::suggest($dom);
        if ( $ts >= $a->{last} ) { $a->{last} = $ts; $a->{err} = $err // ''; $a->{user} = $user; }
    }

    my $delivered = $dbh->prepare(q{SELECT 1 FROM deliveries WHERE recipient = ? AND status = 'delivered' AND ts > ? LIMIT 1});
    my $ins = $dbh->prepare(q{INSERT INTO blocked_recipients (recipient, cpuser, status, source, reason, failures, blocked_at, expires_at)
        VALUES (?, ?, 'blocked', 'auto', ?, ?, ?, ?)
        ON CONFLICT(recipient) DO UPDATE SET cpuser = excluded.cpuser, status = 'blocked', source = 'auto', reason = excluded.reason,
            failures = excluded.failures, blocked_at = excluded.blocked_at, expires_at = excluded.expires_at,
            unblocked_at = NULL, unblocked_by = NULL});

    my @new;
    for my $rcpt ( sort keys %agg ) {
        my $a = $agg{$rcpt};
        my ($dom) = $rcpt =~ /\@(.+)\z/;
        next if defined $accounts->user_by_domain($dom);    # domínio do próprio servidor: nunca bloqueia
        my $hit = $a->{hard} >= $threshold || ( $typo_now && $a->{typo} );
        next if !$hit;
        $delivered->execute( $rcpt, $a->{last} );
        my ($ok) = $delivered->fetchrow_array;
        $delivered->finish;
        next if $ok;    # entregou depois da última falha: endereço válido
        my $reason = $a->{typo} && $a->{hard} < $threshold ? 'typo' : 'hard';
        $ins->execute( $rcpt, $a->{user}, $reason . ': ' . substr( $a->{err}, 0, 200 ), $a->{hard} + 0 || 1,
            $now, $days > 0 ? $now + $days * 86400 : undef );
        push @new, { recipient => $rcpt, cpuser => $a->{user}, reason => $reason, failures => $a->{hard} };
    }

    # bloqueios automáticos vencidos
    my $expired = $dbh->do( q{UPDATE blocked_recipients SET status = 'unblocked', unblocked_at = ?, unblocked_by = 'auto (expirou)'
        WHERE status = 'blocked' AND expires_at IS NOT NULL AND expires_at <= ?}, undef, $now, $now );

    write_file() if @new || ( $expired && $expired > 0 ) || !-e $FILE;
    MailInsight::Util::audit( 'auto', $_->{cpuser}, 'recipient_block', "$_->{recipient} ($_->{reason})" ) for @new;
    return \@new;
}

sub block {
    my ( $rcpt, $cpuser, $actor, $reason ) = @_;
    $rcpt = lc( $rcpt // '' );
    $rcpt =~ s/^\s+|\s+$//g;
    return { ok => 0, error => 'endereço inválido' } if !valid_address($rcpt);
    MailInsight::DB::dbh()->do( q{INSERT INTO blocked_recipients (recipient, cpuser, status, source, reason, failures, blocked_at, expires_at)
        VALUES (?, ?, 'blocked', 'manual', ?, 0, ?, NULL)
        ON CONFLICT(recipient) DO UPDATE SET status = 'blocked', source = 'manual', reason = excluded.reason, blocked_at = excluded.blocked_at,
            expires_at = NULL, unblocked_at = NULL, unblocked_by = NULL, cpuser = COALESCE(excluded.cpuser, cpuser)},
        undef, $rcpt, $cpuser, 'manual: ' . ( $reason // $actor ), time );
    write_file();
    MailInsight::Util::audit( $actor, $cpuser, 'recipient_block', "$rcpt (manual)" );
    return { ok => 1 };
}

# $scope: undef = qualquer conta; arrayref = só destinatários dessas contas
sub unblock {
    my ( $rcpt, $actor, $scope ) = @_;
    $rcpt = lc( $rcpt // '' );
    my $dbh = MailInsight::DB::dbh();
    my $row = $dbh->selectrow_hashref( q{SELECT * FROM blocked_recipients WHERE recipient = ? AND status = 'blocked'}, undef, $rcpt );
    return { ok => 0, error => 'endereço não está bloqueado' } if !$row;
    return { ok => 0, error => 'sem permissão' } if $scope && !grep { defined $row->{cpuser} && $_ eq $row->{cpuser} } @$scope;
    $dbh->do( q{UPDATE blocked_recipients SET status = 'unblocked', unblocked_at = ?, unblocked_by = ? WHERE recipient = ?}, undef, time, $actor, $rcpt );
    write_file();
    MailInsight::Util::audit( $actor, $row->{cpuser}, 'recipient_unblock', $rcpt );
    return { ok => 1, cpuser => $row->{cpuser} };
}

sub list {
    my (%opt) = @_;
    my $sql = q{SELECT * FROM blocked_recipients WHERE status = 'blocked'};
    my @p;
    if ( defined $opt{cpuser} ) { $sql .= ' AND cpuser = ?'; push @p, $opt{cpuser}; }
    elsif ( $opt{scope} ) {
        return [] if !@{ $opt{scope} };
        $sql .= ' AND cpuser IN (' . join( ',', ('?') x @{ $opt{scope} } ) . ')';
        push @p, @{ $opt{scope} };
    }
    $sql .= ' ORDER BY blocked_at DESC LIMIT ' . int( $opt{limit} || 1000 );
    return MailInsight::DB::dbh()->selectall_arrayref( $sql, { Slice => {} }, @p );
}

sub blocked_set {
    return { map { $_->[0] => 1 } @{ MailInsight::DB::dbh()->selectall_arrayref(q{SELECT recipient FROM blocked_recipients WHERE status = 'blocked'}) } };
}

# Arquivo lido pelo Exim (formato lsearch: "endereco: motivo"), gravado de forma atômica
sub write_file {
    my $dir = File::Basename::dirname($FILE);
    if ( !-d $dir ) { require File::Path; File::Path::make_path( $dir, { mode => 0755 } ); }
    my $rows = MailInsight::DB::dbh()->selectcol_arrayref(q{SELECT recipient FROM blocked_recipients WHERE status = 'blocked' ORDER BY recipient});
    my $tmp  = "$FILE.tmp.$$";
    open( my $fh, '>', $tmp ) or return 0;
    print {$fh} "# Mail Insight - blocked recipients (generated automatically, do not edit)\n";
    for my $r (@$rows) { print {$fh} "$r: blocked\n" if valid_address($r); }
    close $fh;
    chmod 0644, $tmp;
    rename $tmp, $FILE or do { unlink $tmp; return 0 };
    return 1;
}

1;
