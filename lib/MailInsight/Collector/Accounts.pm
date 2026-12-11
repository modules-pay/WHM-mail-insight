package MailInsight::Collector::Accounts;

# Mail Insight - liga domínio -> conta cPanel -> revenda
# Fontes: /etc/userdomains ("dominio: usuario") e /etc/trueuserowners ("usuario: dono").
# O mapa é salvo no banco e só é relido quando os arquivos mudam.

use strict;
use utf8;
use warnings;

use MailInsight ();
use MailInsight::DB ();
use MailInsight::Settings ();
use MailInsight::Util ();

sub new {
    my ( $class, %opt ) = @_;
    my $self = bless { domains => {}, owners => {} }, $class;
    $self->refresh( $opt{force} );
    $self->_load;
    return $self;
}

sub refresh {
    my ( $self, $force ) = @_;
    my $ud = $MailInsight::USERDOMAINS;
    my $ow = $MailInsight::OWNERS;
    return if !-r $ud;

    my @a   = stat($ud);
    my @b   = stat($ow);
    my $sig = join( ':', $a[9] // 0, $a[7] // 0, $b[9] // 0, $b[7] // 0 );
    return if !$force && MailInsight::Settings::get('accounts_sig') eq $sig;

    my %domains = _read_colon($ud);
    my %owners  = -r $ow ? _read_colon($ow) : ();

    my %main;
    for my $user ( keys %{ { reverse %domains } } ) {
        $main{$user} = _main_domain($user);
    }
    # Sem DNS= no /var/cpanel/users: usa o domínio mais curto da conta (sem www.)
    my %short;
    for my $d ( keys %domains ) {
        next if $d eq '*' || $d =~ /\Awww\./;
        my $u = $domains{$d};
        $short{$u} = $d if !defined $short{$u} || length($d) < length( $short{$u} );
    }
    $main{$_} //= $short{$_} for keys %short;

    my %users = map { $_ => 1 } ( values %domains, keys %owners );
    delete @users{ 'nobody', '' };

    MailInsight::DB::txn( sub {
        my ($dbh) = @_;
        $dbh->do('DELETE FROM account_domains');
        my $sd = $dbh->prepare('INSERT OR REPLACE INTO account_domains (domain, cpuser) VALUES (?, ?)');
        for my $d ( keys %domains ) {
            next if $d eq '*' || $domains{$d} eq 'nobody';
            $sd->execute( $d, $domains{$d} );
        }
        $dbh->do('DELETE FROM accounts');
        my $sa = $dbh->prepare('INSERT INTO accounts (cpuser, owner, main_domain, updated_at) VALUES (?, ?, ?, ?)');
        $sa->execute( $_, $owners{$_} // 'root', $main{$_}, time ) for sort keys %users;
    } );
    MailInsight::Settings::set( 'accounts_sig', $sig );
    return;
}

sub _load {
    my ($self) = @_;
    my $dbh = MailInsight::DB::dbh();
    $self->{domains} = { map { @$_ } @{ $dbh->selectall_arrayref('SELECT domain, cpuser FROM account_domains') } };
    $self->{owners}  = { map { @$_ } @{ $dbh->selectall_arrayref('SELECT cpuser, owner FROM accounts') } };
    return;
}

sub is_account { my ( $self, $u ) = @_; return defined $u && exists $self->{owners}{$u} ? 1 : 0 }

sub user_by_domain {
    my ( $self, $d ) = @_;
    return if !defined $d || $d eq '';
    return $self->{domains}{ lc $d };
}

sub user_by_address {
    my ( $self, $addr ) = @_;
    return if !defined $addr;
    my $at = rindex( $addr, '@' );
    if ( $at < 0 ) {
        # login com o próprio usuário cPanel (A=dovecot_login:usuario)
        return $self->is_account($addr) ? $addr : undef;
    }
    return $self->user_by_domain( substr( $addr, $at + 1 ) );
}

# Usuário dono de um caminho /homeN/usuario/...
sub user_by_path {
    my ( $self, $path ) = @_;
    return if !defined $path;
    return $1 if "$path/" =~ m{\A/home\d*/([^/]+)/} && $self->is_account($1);
    return;
}

sub _read_colon {
    my ($file) = @_;
    my %out;
    for my $line ( MailInsight::Util::read_lines($file) ) {
        next if $line =~ /\A\s*(?:#|\z)/ || index( $line, ':' ) < 0;
        my ( $k, $v ) = split /:/, $line, 2;
        $k =~ s/^\s+|\s+$//g;
        $v =~ s/^\s+|\s+$//g;
        $out{ lc $k } = $v if $k ne '' && $v ne '';
    }
    return %out;
}

sub _main_domain {
    my ($user) = @_;
    ( my $safe = $user ) =~ s{[/\\]}{}g;
    for my $line ( MailInsight::Util::read_lines("/var/cpanel/users/$safe") ) {
        return lc $1 if $line =~ /\ADNS=(\S+)/;
    }
    return;
}

1;
