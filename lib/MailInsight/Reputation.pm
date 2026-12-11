package MailInsight::Reputation;

# Mail Insight - reputação de envio (consultas DNS públicas)
#
#  - listas negras dos IPs de saída (/var/cpanel/mainip + /etc/mailips)
#  - SPF, DKIM e DMARC dos domínios do servidor
#
# Usa Net::DNS quando disponível (Perl do cPanel); senão, o comando "dig".
# Respostas 127.255.255.x / 127.0.0.255 indicam consulta recusada (ex.: Spamhaus via
# resolvedor público) e ficam como "não verificado".

use strict;
use utf8;
use warnings;

use Socket ();
use MailInsight::DB ();
use MailInsight::Settings ();
use MailInsight::Util ();

# ---------------------------------------------------------------- DNS
my $RES;
sub _resolver {
    return $RES if defined $RES;
    $RES = eval { require Net::DNS; Net::DNS::Resolver->new( tcp_timeout => 5, udp_timeout => 5, retry => 2 ) } || 0;
    return $RES;
}

# (status, [registros])  status: ok | nx | error
sub dns_query {
    my ( $name, $type ) = @_;
    if ( my $res = _resolver() ) {
        my $pkt = $res->send( $name, $type );
        return ( 'error', [] ) if !$pkt;
        my $rcode = $pkt->header->rcode;
        return ( 'nx', [] ) if $rcode eq 'NXDOMAIN';
        return ( 'error', [] ) if $rcode ne 'NOERROR';
        my @out;
        for my $rr ( $pkt->answer ) {
            next if $rr->type ne $type;
            push @out, $type eq 'TXT' ? join( '', $rr->txtdata ) : $type eq 'A' ? $rr->address : $rr->string;
        }
        return ( 'ok', \@out );
    }
    my $r = MailInsight::Util::run( [ 'dig', '+time=5', '+tries=2', '+noall', '+comments', '+answer', $name, $type ], undef, 30 );
    return ( 'error', [] ) if $r->{code} != 0;
    my ($status) = $r->{out} =~ /status: (\w+)/;
    return ( 'error', [] ) if !$status;
    return ( 'nx', [] ) if $status eq 'NXDOMAIN';
    return ( 'error', [] ) if $status ne 'NOERROR';
    my @out;
    for my $l ( split /\n/, $r->{out} ) {
        next if $l =~ /\A;/ || $l !~ /\S/;
        my @f = split /\s+/, $l, 5;
        next if !$f[3] || $f[3] ne $type;
        my $data = $f[4] // '';
        if ( $type eq 'TXT' ) { $data = join '', $data =~ /"((?:[^"\\]|\\.)*)"/g; }
        push @out, $data;
    }
    return ( 'ok', \@out );
}

# ---------------------------------------------------------------- listas negras
sub outbound_ips {
    my %ips;
    my ($main) = MailInsight::Util::read_lines('/var/cpanel/mainip');
    if ( defined $main ) { $main =~ s/\s+//g; $ips{$main} = 1 if $main =~ /\A\d+\.\d+\.\d+\.\d+\z/; }
    for my $l ( MailInsight::Util::read_lines('/etc/mailips') ) {
        my ( undef, $ip ) = split /:/, $l, 2;
        next if !defined $ip;
        $ip =~ s/\s+//g;
        $ips{$ip} = 1 if $ip =~ /\A\d+\.\d+\.\d+\.\d+\z/;
    }
    return sort keys %ips;
}

sub zones { return grep { $_ ne '' } map { s/^\s+|\s+$//gr } split /,/, MailInsight::Settings::get('rbl_zones') }

# (1 listado | 0 limpo | -1 recusado, resposta)
sub rbl_query {
    my ( $ip, $zone ) = @_;
    my $name = join( '.', reverse split /\./, $ip ) . ".$zone";
    my ( $st, $a ) = dns_query( $name, 'A' );
    return ( -1, 'erro de DNS' ) if $st eq 'error';
    return ( 0, '' ) if !@$a;
    my $answer = join ',', @$a;
    return ( -1, $answer ) if grep { /\A127\.255\.255\./ || $_ eq '127.0.0.255' || !/\A127\./ } @$a;
    my ( undef, $txt ) = dns_query( $name, 'TXT' );
    $answer .= ' — ' . substr( $txt->[0], 0, 200 ) if @$txt;
    return ( 1, $answer );
}

sub run_rbl {
    my $dbh = MailInsight::DB::dbh();
    my $sth = $dbh->prepare(q{INSERT INTO rbl_results (ip, zone, listed, answer, checked_at) VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(ip, zone) DO UPDATE SET listed = excluded.listed, answer = excluded.answer, checked_at = excluded.checked_at});
    my @listed;
    for my $ip ( outbound_ips() ) {
        for my $zone ( zones() ) {
            my ( $state, $answer ) = rbl_query( $ip, $zone );
            $sth->execute( $ip, $zone, $state, $answer, time );
            push @listed, { ip => $ip, zone => $zone, answer => $answer } if $state == 1;
        }
    }
    MailInsight::Settings::set( 'rbl_last_check', time );
    return \@listed;
}

sub rbl_results {
    return MailInsight::DB::dbh()->selectall_arrayref( 'SELECT * FROM rbl_results ORDER BY ip, listed DESC, zone', { Slice => {} } );
}

# ---------------------------------------------------------------- SPF / DKIM / DMARC
sub check_domain {
    my ( $domain, $cpuser ) = @_;
    my ( $st, $txt ) = dns_query( $domain, 'TXT' );
    my $down = $st eq 'error' || $st eq 'nx';

    my ( $spf, $spf_rec ) = ('error');
    if ( !$down ) {
        my @spf = grep { /\Av=spf1/i } @$txt;
        $spf_rec = $spf[0];
        if    ( !@spf )     { $spf = 'missing' }
        elsif ( @spf > 1 )  { $spf = 'multiple' }
        elsif ( $spf[0] =~ /[+]?all\s*\z/i && $spf[0] !~ /[-~?]all\s*\z/i ) { $spf = 'pass_all' }
        else                { $spf = 'ok' }
    }

    my $dkim = 'error';
    if ( !$down ) {
        my $sel = MailInsight::Settings::get( 'dkim_selector', 'default' ) || 'default';
        my ( $s2, $t2 ) = dns_query( "$sel._domainkey.$domain", 'TXT' );
        $dkim = $s2 eq 'error' ? 'error' : ( grep { /p=/i } @$t2 ) ? 'ok' : 'missing';
    }

    my ( $dmarc, $dmarc_rec ) = ('error');
    if ( !$down ) {
        my ( $s3, $t3 ) = dns_query( "_dmarc.$domain", 'TXT' );
        if ( $s3 eq 'error' ) { $dmarc = 'error' }
        else {
            ($dmarc_rec) = grep { /\Av=DMARC1/i } @$t3;
            $dmarc = !$dmarc_rec ? 'missing' : $dmarc_rec =~ /p\s*=\s*(none|quarantine|reject)/i ? lc $1 : 'none';
        }
    }

    my %row = ( domain => $domain, cpuser => $cpuser, spf => $spf, spf_record => $spf_rec,
        dkim => $dkim, dmarc => $dmarc, dmarc_record => $dmarc_rec, checked_at => time );
    MailInsight::DB::dbh()->do( q{INSERT OR REPLACE INTO dns_auth (domain, cpuser, spf, spf_record, dkim, dmarc, dmarc_record, checked_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)}, undef, @row{qw(domain cpuser spf spf_record dkim dmarc dmarc_record checked_at)} );
    return \%row;
}

sub _domain_filter { my $c = shift; return "$c NOT LIKE 'www.%' AND $c NOT LIKE 'mail.%'" }

sub run_dns_batch {
    my ($limit) = @_;
    $limit ||= MailInsight::Settings::get_int( 'dns_auth_per_run', 300 );
    my $dbh  = MailInsight::DB::dbh();
    my $rows = $dbh->selectall_arrayref( q{SELECT ad.domain, ad.cpuser FROM account_domains ad
        LEFT JOIN dns_auth d ON d.domain = ad.domain WHERE } . _domain_filter('ad.domain') . q{
        ORDER BY COALESCE(d.checked_at, 0) ASC LIMIT } . int($limit) );
    check_domain(@$_) for @$rows;
    $dbh->do('DELETE FROM dns_auth WHERE domain NOT IN (SELECT domain FROM account_domains)');
    MailInsight::Settings::set( 'dns_auth_last_check', time );
    return scalar @$rows;
}

sub run_dns_user {
    my ($cpuser) = @_;
    my $doms = MailInsight::DB::dbh()->selectcol_arrayref( "SELECT domain FROM account_domains WHERE cpuser = ? AND " . _domain_filter('domain'), undef, $cpuser );
    check_domain( $_, $cpuser ) for @$doms;
    return scalar @$doms;
}

sub dns_results {
    my ( $scope, $only_problems ) = @_;
    my $sql = 'SELECT * FROM dns_auth WHERE 1 = 1';
    my @p;
    if ($scope) {
        return [] if !@$scope;
        $sql .= ' AND cpuser IN (' . join( ',', ('?') x @$scope ) . ')';
        push @p, @$scope;
    }
    $sql .= q{ AND (spf <> 'ok' OR dkim <> 'ok' OR dmarc = 'missing')} if $only_problems;
    $sql .= ' ORDER BY cpuser, domain';
    return MailInsight::DB::dbh()->selectall_arrayref( $sql, { Slice => {} }, @p );
}

1;
