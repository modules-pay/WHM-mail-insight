package MailInsight::WHM::Acl;

# Mail Insight - permissões no WHM
#  - root, ou revenda com ACL "all" -> vê tudo (scope undef)
#  - revenda                        -> só as contas que ela possui (+ a própria conta)
#  - qualquer outro                 -> sem acesso

use strict;
use utf8;
use warnings;

use Digest::SHA ();
use MailInsight ();
use MailInsight::DB ();
use MailInsight::Settings ();
use MailInsight::Util ();

sub new {
    my ($class) = @_;
    my $self = bless { user => $ENV{REMOTE_USER} // '', root => 0, allowed => 0, scope => [] }, $class;
    my $user = $self->{user};
    return $self if $user eq '';

    if ( $user eq 'root' ) {
        @$self{qw(root allowed)} = ( 1, 1 );
        $self->{scope} = undef;
        return $self;
    }

    my $acls;
    for my $l ( MailInsight::Util::read_lines($MailInsight::RESELLERS) ) {
        my ( $name, $list ) = split /:/, $l, 2;
        next if !defined $list;
        $name =~ s/\s+//g;
        if ( $name eq $user ) { $acls = [ map { s/\s+//gr } split /,/, $list ]; last; }
    }
    return $self if !$acls;    # não é revenda

    $self->{allowed} = 1;
    if ( grep { $_ eq 'all' } @$acls ) {
        $self->{root}  = 1;
        $self->{scope} = undef;
        return $self;
    }
    $self->{scope} = MailInsight::DB::dbh()->selectcol_arrayref(
        'SELECT cpuser FROM accounts WHERE owner = ? OR cpuser = ? ORDER BY cpuser', undef, $user, $user );
    return $self;
}

sub user    { return $_[0]{user} }
sub root    { return $_[0]{root} }
sub allowed { return $_[0]{allowed} }
sub scope   { return $_[0]{scope} }

sub can {
    my ( $self, $cpuser ) = @_;
    return 0 if !$self->{allowed} || !defined $cpuser || $cpuser eq '';
    if ( !$self->{scope} ) {
        my ($x) = MailInsight::DB::dbh()->selectrow_array( 'SELECT 1 FROM accounts WHERE cpuser = ?', undef, $cpuser );
        return $x ? 1 : 0;
    }
    return ( grep { $_ eq $cpuser } @{ $self->{scope} } ) ? 1 : 0;
}

# Token CSRF do dia (aceita também o do dia anterior)
sub csrf {
    my ( $self, $days_ago ) = @_;
    my $secret = MailInsight::Settings::get('csrf_secret');
    if ( $secret eq '' ) {
        open( my $fh, '<:raw', '/dev/urandom' ) or die "sem /dev/urandom\n";
        read( $fh, my $b, 32 );
        close $fh;
        $secret = unpack( 'H*', $b );
        MailInsight::Settings::set( 'csrf_secret', $secret );
    }
    my $day = MailInsight::Util::ymd( time - ( $days_ago || 0 ) * 86400 );
    return Digest::SHA::hmac_sha256_hex( "$self->{user}|$day", $secret );
}

sub check_csrf {
    my ( $self, $token ) = @_;
    return 0 if !defined $token || $token eq '';
    for my $d ( 0, 1 ) {
        my $good = $self->csrf($d);
        next if length $good != length $token;
        my $diff = 0;
        $diff |= ord( substr( $good, $_, 1 ) ) ^ ord( substr( $token, $_, 1 ) ) for 0 .. length($good) - 1;
        return 1 if !$diff;
    }
    return 0;
}

1;
