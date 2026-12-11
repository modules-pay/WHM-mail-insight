package MailInsight::Collector::Providers;

# Mail Insight - classifica o provedor de destino
# Ordem: entrega local -> regra por MX (H=) -> regra por domínio -> "outros".
# Padrões são sufixos: ".google.com" casa com "gmail-smtp-in.l.google.com";
# "gmail.com" casa com o domínio exato e seus subdomínios.

use strict;
use utf8;
use warnings;

use MailInsight::DB ();

use constant LOCAL => 'local';
use constant OTHER => 'outros';

sub new {
    my ($class) = @_;
    my $self = bless { mx => [], domain => [], cache => {} }, $class;
    my $rows = MailInsight::DB::dbh()->selectall_arrayref(
        'SELECT provider, match_type, pattern FROM provider_rules WHERE enabled = 1 ORDER BY priority, id', { Slice => {} } );
    for my $r (@$rows) {
        my $p = lc $r->{pattern};
        $p =~ s/^\s+|\s+$//g;
        next if $p eq '';
        push @{ $self->{ $r->{match_type} eq 'mx' ? 'mx' : 'domain' } }, [ $r->{provider}, $p ];
    }
    return $self;
}

sub classify {
    my ( $self, $local, $mx, $domain ) = @_;
    return LOCAL if $local;
    my $key = ( $mx // '' ) . '|' . ( $domain // '' );
    return $self->{cache}{$key} if exists $self->{cache}{$key};

    my $result = OTHER;
    if ( defined $mx && $mx ne '' ) {
        for my $r ( @{ $self->{mx} } ) {
            if ( _matches( $mx, $r->[1] ) ) { $result = $r->[0]; last; }
        }
    }
    if ( $result eq OTHER && defined $domain && $domain ne '' ) {
        for my $r ( @{ $self->{domain} } ) {
            if ( _matches( $domain, $r->[1] ) ) { $result = $r->[0]; last; }
        }
    }
    $self->{cache} = {} if keys %{ $self->{cache} } > 20000;
    return $self->{cache}{$key} = $result;
}

sub _matches {
    my ( $value, $pattern ) = @_;
    if ( substr( $pattern, 0, 1 ) eq '.' ) {
        return 1 if $value eq substr( $pattern, 1 );
        return length($value) >= length($pattern) && substr( $value, -length($pattern) ) eq $pattern;
    }
    return 1 if $value eq $pattern;
    my $suf = ".$pattern";
    return length($value) > length($suf) && substr( $value, -length($suf) ) eq $suf;
}

# Rótulos de exibição (chave => nome)
sub labels {
    my %l;
    my $rows = MailInsight::DB::dbh()->selectall_arrayref('SELECT provider, label FROM provider_rules ORDER BY priority, id');
    for my $r (@$rows) { $l{ $r->[0] } //= $r->[1]; }
    return \%l;
}

1;
