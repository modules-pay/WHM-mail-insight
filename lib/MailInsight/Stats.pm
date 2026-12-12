package MailInsight::Stats;

# Mail Insight - consultas compartilhadas entre WHM e cPanel
#
# Períodos: 24h | 7d | 30d | year (12 meses) | total | custom (from/to AAAA-MM-DD)
# Escopo: undef = todas as contas (root); arrayref = só essas contas (revenda/cliente)
# "sent" = delivered + failed

use strict;
use utf8;
use warnings;

use POSIX ();
use MailInsight::DB ();
use MailInsight::Util ();

our @PERIODS = qw(24h 7d 30d year total);
our @DIMS    = qw(provider mailbox source script);

sub new {
    my ( $class, $scope ) = @_;
    return bless { scope => $scope, dbh => MailInsight::DB::dbh() }, $class;
}

sub valid_period {
    my ($p) = @_;
    return ( defined $p && grep { $_ eq $p } @PERIODS, 'custom' ) ? $p : '24h';
}

sub set_range {
    my ( $self, $from, $to ) = @_;
    my $re = qr/\A\d{4}-\d\d-\d\d\z/;
    $self->{from} = ( defined $from && $from =~ $re ) ? $from : undef;
    $self->{to}   = ( defined $to   && $to   =~ $re ) ? $to   : undef;
    ( $self->{from}, $self->{to} ) = ( $self->{to}, $self->{from} )
      if $self->{from} && $self->{to} && $self->{from} gt $self->{to};
    return;
}

sub range_from { my $s = shift; return $s->{from} // MailInsight::Util::ymd( time - 29 * 86400 ) }
sub range_to   { my $s = shift; return $s->{to}   // MailInsight::Util::ymd(time) }

sub row {
    my ( $d, $df, $f ) = map { ( $_ // 0 ) + 0 } @_[ 0 .. 2 ];
    return { delivered => $d, deferred => $df, failed => $f, sent => $d + $f };
}

sub fail_rate {
    my ($r) = @_;
    return $r->{sent} > 0 ? sprintf( '%.1f', $r->{failed} * 100 / $r->{sent} ) + 0 : 0;
}

# (tabela, condição, @params) do período
sub _period_sql {
    my ( $self, $p ) = @_;
    my $now = time;
    return ( 'agg_hourly', 'bucket >= ?', int( $now / 3600 ) * 3600 - 23 * 3600 ) if $p eq '24h';
    return ( 'agg_daily', 'day >= ?', MailInsight::Util::ymd( $now - 6 * 86400 ) )  if $p eq '7d';
    return ( 'agg_daily', 'day >= ?', MailInsight::Util::ymd( $now - 29 * 86400 ) ) if $p eq '30d';
    return ( 'agg_monthly', 'month >= ?', MailInsight::Util::months_ago(11) )      if $p eq 'year';
    return ( 'agg_daily', 'day BETWEEN ? AND ?', $self->range_from, $self->range_to ) if $p eq 'custom';
    return ( 'totals', '1 = 1' );
}

# (condição, @params) do escopo
sub _scope_sql {
    my ( $self, $cpuser, $col ) = @_;
    $col ||= 'cpuser';
    my $scope = $self->{scope};
    if ( defined $cpuser ) {
        return ('1 = 0') if $scope && !grep { $_ eq $cpuser } @$scope;
        return ( "$col = ?", $cpuser );
    }
    return ('1 = 1') if !$scope;
    return ('1 = 0') if !@$scope;
    return ( "$col IN (" . join( ',', ('?') x @$scope ) . ')', @$scope );
}

sub summary {
    my ( $self, $period, $cpuser ) = @_;
    my ( $t, $tw, @tp ) = $self->_period_sql($period);
    my ( $sw, @sp ) = $self->_scope_sql($cpuser);
    my @r = $self->{dbh}->selectrow_array(
        "SELECT SUM(delivered), SUM(deferred), SUM(failed) FROM $t WHERE dim = 'all' AND $tw AND $sw", undef, @tp, @sp );
    return row(@r);
}

sub summary_all {
    my ( $self, $cpuser ) = @_;
    return { map { $_ => $self->summary( $_, $cpuser ) } @PERIODS };
}

# Uma linha por conta com o envio de todos os períodos
sub accounts_table {
    my ( $self, $search, $owner ) = @_;
    my ( $sw, @sp ) = $self->_scope_sql( undef, 'a.cpuser' );
    my $sql = "SELECT a.cpuser, a.owner, a.main_domain FROM accounts a WHERE $sw";
    my @p   = @sp;
    if ( defined $search && $search ne '' ) {
        $sql .= ' AND (a.cpuser LIKE ? OR a.main_domain LIKE ? OR a.cpuser IN (SELECT cpuser FROM account_domains WHERE domain LIKE ?))';
        push @p, ("%$search%") x 3;
    }
    if ( defined $owner && $owner ne '' ) { $sql .= ' AND a.owner = ?'; push @p, $owner; }

    my %rows;
    for my $r ( @{ $self->{dbh}->selectall_arrayref( $sql, { Slice => {} }, @p ) } ) {
        $r->{p} = { map { $_ => row() } @PERIODS };
        $rows{ $r->{cpuser} } = $r;
    }
    return [] if !%rows;

    for my $period (@PERIODS) {
        my ( $t, $tw, @tp ) = $self->_period_sql($period);
        my ( $sw2, @sp2 ) = $self->_scope_sql;
        my $res = $self->{dbh}->selectall_arrayref(
            "SELECT cpuser, SUM(delivered), SUM(deferred), SUM(failed) FROM $t WHERE dim = 'all' AND $tw AND $sw2 GROUP BY cpuser",
            undef, @tp, @sp2 );
        for my $r (@$res) {
            $rows{ $r->[0] }{p}{$period} = row( @$r[ 1 .. 3 ] ) if $rows{ $r->[0] };
        }
    }
    return [ values %rows ];
}

# Quebra por dimensão
sub by_dim {
    my ( $self, $dim, $period, $cpuser, $limit ) = @_;
    return [] if !grep { $_ eq $dim } @DIMS;
    $limit = int( $limit || 100 );
    my ( $t, $tw, @tp ) = $self->_period_sql($period);
    my ( $sw, @sp ) = $self->_scope_sql($cpuser);
    my $res = $self->{dbh}->selectall_arrayref(
        "SELECT dim_value, SUM(delivered), SUM(deferred), SUM(failed) FROM $t WHERE dim = ? AND $tw AND $sw
         GROUP BY dim_value ORDER BY (SUM(delivered) + SUM(failed)) DESC, SUM(deferred) DESC LIMIT $limit",
        undef, $dim, @tp, @sp );
    return [ map { { value => $_->[0], %{ row( @$_[ 1 .. 3 ] ) } } } @$res ];
}

# Contas que mais enviaram para um valor de dimensão (ex.: provedor "google")
sub accounts_for {
    my ( $self, $dim, $value, $period, $limit ) = @_;
    return [] if !grep { $_ eq $dim } @DIMS;
    $limit = int( $limit || 50 );
    my ( $t, $tw, @tp ) = $self->_period_sql($period);
    my ( $sw, @sp ) = $self->_scope_sql;
    my $res = $self->{dbh}->selectall_arrayref(
        "SELECT cpuser, SUM(delivered), SUM(deferred), SUM(failed) FROM $t WHERE dim = ? AND dim_value = ? AND $tw AND $sw
         GROUP BY cpuser ORDER BY (SUM(delivered) + SUM(failed)) DESC LIMIT $limit",
        undef, $dim, $value, @tp, @sp );
    return [ map { { value => $_->[0], %{ row( @$_[ 1 .. 3 ] ) } } } @$res ];
}

# Série para o gráfico: [ { label, delivered, deferred, failed, sent } ]
sub series {
    my ( $self, $period, $cpuser ) = @_;
    my ( $sw, @sp ) = $self->_scope_sql($cpuser);
    my $dbh = $self->{dbh};
    my ( @keys, %labels, $res );

    if ( $period eq '24h' ) {
        my $end = int( time / 3600 ) * 3600;
        for ( my $t = $end - 23 * 3600 ; $t <= $end ; $t += 3600 ) {
            push @keys, $t;
            $labels{$t} = POSIX::strftime( '%Hh', localtime $t );
        }
        $res = $dbh->selectall_arrayref(
            "SELECT bucket, SUM(delivered), SUM(deferred), SUM(failed) FROM agg_hourly WHERE dim = 'all' AND bucket >= ? AND $sw GROUP BY bucket",
            undef, $keys[0], @sp );
    }
    elsif ( $period eq 'year' || $period eq 'total' ) {
        my $start;
        if ( $period eq 'year' ) { $start = MailInsight::Util::months_ago(11) }
        else {
            ($start) = $dbh->selectrow_array( "SELECT MIN(month) FROM agg_monthly WHERE dim = 'all' AND $sw", undef, @sp );
            $start ||= MailInsight::Util::ym(time);
        }
        my $end = MailInsight::Util::ym(time);
        my ( $y, $m ) = split /-/, $start;
        while (1) {
            my $k = sprintf( '%04d-%02d', $y, $m );
            last if $k gt $end;
            push @keys, $k;
            $labels{$k} = sprintf( '%02d/%02d', $m, $y % 100 );
            if ( ++$m > 12 ) { $m = 1; $y++; }
        }
        $res = $dbh->selectall_arrayref(
            "SELECT month, SUM(delivered), SUM(deferred), SUM(failed) FROM agg_monthly WHERE dim = 'all' AND month >= ? AND $sw GROUP BY month",
            undef, $start, @sp );
    }
    else {
        my ( $from, $to );
        if ( $period eq 'custom' ) { ( $from, $to ) = ( $self->range_from, $self->range_to ) }
        else {
            $from = MailInsight::Util::ymd( time - ( $period eq '7d' ? 6 : 29 ) * 86400 );
            $to   = MailInsight::Util::ymd(time);
        }
        my ( $fy, $fm, $fd ) = split /-/, $from;
        my $t     = POSIX::mktime( 0, 0, 12, $fd, $fm - 1, $fy - 1900 );
        my $guard = 0;
        while ( $guard++ < 800 ) {
            my $d = MailInsight::Util::ymd($t);
            last if $d gt $to;
            push @keys, $d;
            $labels{$d} = POSIX::strftime( '%d/%m', localtime $t );
            $t += 86400;
        }
        $res = $dbh->selectall_arrayref(
            "SELECT day, SUM(delivered), SUM(deferred), SUM(failed) FROM agg_daily WHERE dim = 'all' AND day BETWEEN ? AND ? AND $sw GROUP BY day",
            undef, $from, $to, @sp );
    }

    my %data = map { $_->[0] => row( @$_[ 1 .. 3 ] ) } @$res;
    return [ map { { label => $labels{$_}, %{ $data{$_} || row() } } } @keys ];
}

# Últimas entregas (tabela de eventos)
sub last_deliveries {
    my ( $self, $cpuser, $limit, $status, $provider ) = @_;
    my ( $sw, @sp ) = $self->_scope_sql( $cpuser, 'd.cpuser' );
    my $sql = "SELECT d.ts, d.cpuser, d.recipient, d.provider, d.status, d.error, d.mx_host,
                      m.mailbox, m.sender, m.source, m.script, m.subject, m.client_ip
               FROM deliveries d LEFT JOIN messages m ON m.msgid = d.msgid WHERE $sw";
    my @p = @sp;
    if ( defined $status && $status eq 'failed' ) { $sql .= q{ AND d.status IN ('failed', 'discarded', 'refused')}; }
    elsif ( defined $status && grep { $_ eq $status } qw(delivered deferred discarded refused) ) { $sql .= ' AND d.status = ?'; push @p, $status; }
    if ( defined $provider && $provider ne '' ) { $sql .= ' AND d.provider = ?'; push @p, $provider; }
    $limit = int( $limit || 100 );
    $limit = 1000 if $limit > 1000;
    $sql .= " ORDER BY d.ts DESC, d.id DESC LIMIT $limit";
    return $self->{dbh}->selectall_arrayref( $sql, { Slice => {} }, @p );
}

sub top_domains {
    my ( $self, $cpuser, $days, $limit ) = @_;
    my ( $sw, @sp ) = $self->_scope_sql($cpuser);
    $limit = int( $limit || 20 );
    my $res = $self->{dbh}->selectall_arrayref(
        "SELECT rcpt_domain, SUM(status = 'delivered'), SUM(status = 'deferred'), SUM(status IN ('failed', 'discarded', 'refused'))
         FROM deliveries WHERE ts >= ? AND rcpt_domain IS NOT NULL AND $sw
         GROUP BY rcpt_domain ORDER BY COUNT(*) DESC LIMIT $limit",
        undef, time - ( $days || 30 ) * 86400, @sp );
    return [ map { { value => $_->[0], %{ row( @$_[ 1 .. 3 ] ) } } } @$res ];
}

sub last_hour_count {
    my ( $self, $cpuser ) = @_;
    my ($n) = $self->{dbh}->selectrow_array( 'SELECT COUNT(*) FROM deliveries WHERE cpuser = ? AND ts >= ?', undef, $cpuser, time - 3600 );
    return $n || 0;
}

# Destinatários que falharam e têm domínio provavelmente digitado errado
# [ { recipient, domain, suggestion, attempts, last_ts, cpuser } ]
sub typo_recipients {
    my ( $self, $cpuser, $days ) = @_;
    require MailInsight::Typo;
    my ( $sw, @sp ) = $self->_scope_sql( $cpuser, 'cpuser' );
    my $rows = $self->{dbh}->selectall_arrayref(
        "SELECT recipient, rcpt_domain, cpuser, COUNT(*), MAX(ts) FROM deliveries
         WHERE status IN ('failed', 'refused') AND ts >= ? AND rcpt_domain IS NOT NULL AND $sw
         GROUP BY recipient, rcpt_domain, cpuser ORDER BY MAX(ts) DESC",
        undef, time - ( $days || 30 ) * 86400, @sp );
    my @out;
    for my $r (@$rows) {
        my $sug = MailInsight::Typo::suggest( $r->[1] ) or next;
        ( my $fixed = $r->[0] ) =~ s/\@[^@]+\z/\@$sug/;
        push @out, { recipient => $r->[0], domain => $r->[1], suggestion => $sug, fixed => $fixed,
            cpuser => $r->[2], attempts => $r->[3], last_ts => $r->[4] };
    }
    return \@out;
}

# Quantas mensagens o cPanel descartou por limite no período
sub discarded_count {
    my ( $self, $cpuser, $seconds ) = @_;
    my ( $sw, @sp ) = $self->_scope_sql( $cpuser, 'cpuser' );
    my ($n) = $self->{dbh}->selectrow_array( "SELECT COUNT(*) FROM deliveries WHERE status = 'discarded' AND ts >= ? AND $sw",
        undef, time - ( $seconds || 86400 ), @sp );
    return $n || 0;
}

# IPs distintos que autenticaram cada caixa
sub mailbox_ips {
    my ( $self, $cpuser, $seconds ) = @_;
    my $res = $self->{dbh}->selectall_arrayref(
        "SELECT mailbox, COUNT(DISTINCT client_ip) AS ips, GROUP_CONCAT(DISTINCT client_ip) AS list
         FROM messages WHERE cpuser = ? AND source = 'smtp_auth' AND ts >= ? AND client_ip IS NOT NULL
         GROUP BY mailbox", { Slice => {} }, $cpuser, time - ( $seconds || 86400 ) );
    return { map { $_->{mailbox} => $_ } @$res };
}

1;
