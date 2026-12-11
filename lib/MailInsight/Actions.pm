package MailInsight::Actions;

# Mail Insight - ações sobre as contas
#
#  - envio:   suspender/reativar, reter/liberar (whmapi1)
#  - limite:  MAX_EMAIL_PER_HOUR (whmapi1 modifyacct)
#  - senha:   troca a senha de uma caixa (uapi --user Email passwd_pop)
#  - scripts: lista os .php de uma pasta e bloqueia/desbloqueia (chmod 000 / 0644)
#
# Todas as ações ficam registradas em actions_log.

use strict;
use utf8;
use warnings;

use Cwd ();
use MailInsight::Util ();

use constant WHMAPI => '/usr/local/cpanel/bin/whmapi1';
use constant UAPI   => '/usr/local/cpanel/bin/uapi';

use constant SUSPENDED_FILE => '/etc/outgoing_mail_suspended_users';
use constant HOLD_FILE      => '/etc/outgoing_mail_hold_users';

# ---------------------------------------------------------------- APIs do cPanel
sub whmapi {
    my ( $func, %args ) = @_;
    my $r    = MailInsight::Util::run( [ WHMAPI, '--output=json', $func, map { "$_=$args{$_}" } sort keys %args ] );
    my $json = MailInsight::Util::json_decode( $r->{out} );
    if ( ref $json ne 'HASH' ) {
        my $e = $r->{err} || $r->{out} || 'whmapi1 sem resposta';
        $e =~ s/\s+\z//;
        return { ok => 0, error => $e };
    }
    my $ok = ( $json->{metadata}{result} // 0 ) == 1 ? 1 : 0;
    return { ok => $ok, data => $json->{data}, error => $ok ? '' : ( $json->{metadata}{reason} // 'erro' ) };
}

sub uapi {
    my ( $user, $module, $func, %args ) = @_;
    my $r    = MailInsight::Util::run( [ UAPI, "--user=$user", '--output=json', $module, $func, map { "$_=$args{$_}" } sort keys %args ] );
    my $json = MailInsight::Util::json_decode( $r->{out} );
    return { ok => 0, error => ( $r->{err} || 'uapi sem resposta' ) } if ref $json ne 'HASH';
    my $res = $json->{result} || {};
    my $ok  = ( $res->{status} // 0 ) == 1 ? 1 : 0;
    my $err = $res->{errors};
    return { ok => $ok, data => $res->{data}, error => $ok ? '' : ( ref $err eq 'ARRAY' ? join( '; ', @$err ) : ( $err // 'erro' ) ) };
}

# ---------------------------------------------------------------- envio
my ( $SUSP, $HOLD );

sub _list_file {
    my ($file) = @_;
    my %h;
    for my $l ( MailInsight::Util::read_lines($file) ) {
        my ($u) = split /:/, $l, 2;
        next if !defined $u;
        $u =~ s/^\s+|\s+$//g;
        $h{$u} = 1 if $u ne '';
    }
    return \%h;
}

# active | suspended | hold
sub outgoing_status {
    my ($user) = @_;
    $SUSP //= _list_file(SUSPENDED_FILE);
    $HOLD //= _list_file(HOLD_FILE);
    return 'suspended' if $SUSP->{$user};
    return 'hold'      if $HOLD->{$user};
    return 'active';
}

sub outgoing {
    my ( $op, $user, $actor ) = @_;
    my %map = (
        suspend   => 'suspend_outgoing_email',
        unsuspend => 'unsuspend_outgoing_email',
        hold      => 'hold_outgoing_email',
        release   => 'release_outgoing_email',
    );
    return { ok => 0, error => 'ação inválida' } if !$map{$op};
    my $r = whmapi( $map{$op}, user => $user );
    undef $SUSP;
    undef $HOLD;
    MailInsight::Util::audit( $actor, $user, "outgoing_$op", $r->{ok} ? 'ok' : $r->{error} );
    return $r;
}

# ---------------------------------------------------------------- limite por hora
sub server_default_limit {
    for my $l ( MailInsight::Util::read_lines('/var/cpanel/cpanel.config') ) {
        return $1 + 0 if $l =~ /\Amaxemailsperhour=(\d+)/;
    }
    return 0;
}

# { account => n|undef, server => n, effective => n }  (0 = ilimitado)
sub limits {
    my ($user) = @_;
    ( my $safe = $user ) =~ s{[/\\]}{}g;
    my $account;
    for my $l ( MailInsight::Util::read_lines("/var/cpanel/users/$safe") ) {
        if ( $l =~ /\AMAX_EMAIL_PER_HOUR=(.*)\z/ ) {
            my $v = $1;
            $account = ( $v eq '' || lc $v eq 'unlimited' ) ? 0 : $v + 0;
        }
    }
    my $server = server_default_limit();
    return { account => $account, server => $server, effective => ( $account ? $account : $server ) };
}

sub set_limit {
    my ( $user, $limit, $actor ) = @_;
    my $v = $limit > 0 ? int($limit) : 'unlimited';
    my $r = whmapi( 'modifyacct', user => $user, MAX_EMAIL_PER_HOUR => $v );
    MailInsight::Util::audit( $actor, $user, 'set_hourly_limit', $v . ( $r->{ok} ? '' : " — $r->{error}" ) );
    return $r;
}

# ---------------------------------------------------------------- senha da caixa
sub reset_password {
    my ( $mailbox, $user, $accounts, $actor ) = @_;
    $mailbox = lc( $mailbox // '' );
    return { ok => 0, error => 'endereço inválido' } if $mailbox !~ /\A[^\s@]+@[^\s@]+\.[^\s@]+\z/;
    return { ok => 0, error => 'a caixa não pertence à conta' } if ( $accounts->user_by_address($mailbox) // '' ) ne $user;
    my ( $local, $domain ) = split /@/, $mailbox, 2;
    my $pw = generate_password();
    my $r  = uapi( $user, 'Email', 'passwd_pop', email => $local, domain => $domain, password => $pw );
    MailInsight::Util::audit( $actor, $user, 'mailbox_password', $mailbox . ( $r->{ok} ? '' : " — $r->{error}" ) );
    $r->{password} = $r->{ok} ? $pw : '';
    return $r;
}

sub generate_password {
    my ($len) = @_;
    $len ||= 18;
    my @sets = ( 'abcdefghijkmnpqrstuvwxyz', 'ABCDEFGHJKLMNPQRSTUVWXYZ', '23456789', '!@#%*-_=+' );
    my $all  = join '', @sets;
    my @pw   = map { substr( $_, _rand( length $_ ), 1 ) } @sets;
    push @pw, substr( $all, _rand( length $all ), 1 ) while @pw < $len;
    for ( my $i = $#pw ; $i > 0 ; $i-- ) {    # Fisher-Yates
        my $j = _rand( $i + 1 );
        @pw[ $i, $j ] = @pw[ $j, $i ];
    }
    return join '', @pw;
}

# inteiro aleatório em [0, n) usando /dev/urandom
sub _rand {
    my ($n) = @_;
    if ( open( my $fh, '<:raw', '/dev/urandom' ) ) {
        read( $fh, my $b, 4 );
        close $fh;
        return unpack( 'L', $b ) % $n;
    }
    return int( rand($n) );
}

# ---------------------------------------------------------------- scripts PHP
my %PATTERNS = (
    'mail('       => qr/\bmail\s*\(/i,
    'PHPMailer'   => qr/PHPMailer/i,
    'wp_mail'     => qr/\bwp_mail\s*\(/i,
    'SwiftMailer' => qr/Swift_Mailer|Symfony\\Component\\Mailer/i,
    'base64_decode' => qr/base64_decode\s*\(/i,
    'eval'        => qr/\beval\s*\(/i,
    'gzinflate'   => qr/gzinflate\s*\(/i,
);
my %SUSPICIOUS = map { $_ => 1 } qw(base64_decode eval gzinflate);

# Confere se o caminho real fica dentro do home da conta
sub safe_path {
    my ( $path, $user ) = @_;
    return if !defined $path || $path eq '';
    my $real = Cwd::realpath($path);
    return if !defined $real;
    return "$real/" =~ m{\A/home\d*/\Q$user\E/} ? $real : undef;
}

sub script_candidates {
    my ( $dir, $user ) = @_;
    my $real = safe_path( $dir, $user );
    return [] if !$real || !-d $real;
    opendir( my $dh, $real ) or return [];
    my @files = grep { /\.php\z/i && -f "$real/$_" } readdir $dh;
    closedir $dh;

    my @out;
    for my $name (@files) {
        my $f     = "$real/$name";
        my @st    = stat($f);
        my $perms = $st[2] & 07777;
        my @hits;
        if ( $perms != 0 && open( my $fh, '<:raw', $f ) ) {
            read( $fh, my $content, 524288 );
            close $fh;
            for my $k ( sort keys %PATTERNS ) { push @hits, $k if $content =~ $PATTERNS{$k}; }
        }
        push @out, {
            file => $f, name => $name, size => $st[7], mtime => $st[9], perms => sprintf( '%04o', $perms ),
            blocked => $perms == 0 ? 1 : 0, hits => \@hits, suspicious => ( grep { $SUSPICIOUS{$_} } @hits ) ? 1 : 0,
        };
    }
    @out = sort { ( @{ $b->{hits} } ? 1 : 0 ) <=> ( @{ $a->{hits} } ? 1 : 0 ) || $b->{mtime} <=> $a->{mtime} } @out;
    return \@out;
}

sub block_script {
    my ( $file, $user, $actor ) = @_;
    my $real = safe_path( $file, $user );
    return { ok => 0, error => 'arquivo inválido' } if !$real || !-f $real || $real !~ /\.php\z/i;
    my $old = sprintf( '%04o', ( stat $real )[2] & 07777 );
    my $ok  = chmod( 0000, $real ) ? 1 : 0;
    MailInsight::Util::audit( $actor, $user, 'script_block', "$real (era $old)" );
    return { ok => $ok, error => $ok ? '' : 'chmod falhou' };
}

sub unblock_script {
    my ( $file, $user, $actor ) = @_;
    my $real = safe_path( $file, $user );
    return { ok => 0, error => 'arquivo inválido' } if !$real || !-f $real;
    my $ok = chmod( 0644, $real ) ? 1 : 0;
    MailInsight::Util::audit( $actor, $user, 'script_unblock', $real );
    return { ok => $ok, error => $ok ? '' : 'chmod falhou' };
}

1;
