package MailInsight::Typo;

# Mail Insight - detecta domínios de destino provavelmente digitados errado
#
#   suggest('gmail.con')   -> 'gmail.com'
#   suggest('hotamil.com') -> 'hotmail.com'
#   suggest('empresa.com') -> undef
#
# Compara com os provedores mais usados (distância de Damerau-Levenshtein) e
# corrige terminações comuns (.con, .cmo, .comm, .com.be...). Domínios reais que
# parecem com os populares (mail.com, ymail.com, me.com...) nunca são marcados.

use strict;
use utf8;
use warnings;

our @POPULAR = qw(
  gmail.com hotmail.com outlook.com live.com yahoo.com icloud.com msn.com aol.com
  yahoo.com.br hotmail.com.br outlook.com.br live.com.br
  uol.com.br bol.com.br terra.com.br ig.com.br globo.com globomail.com r7.com
);

# Domínios reais parecidos com os populares: nunca são considerados erro
our %REAL = map { $_ => 1 } ( @POPULAR, qw(
  mail.com gmx.com gmx.net ymail.com rocketmail.com me.com mac.com aol.com.br
  zoho.com proton.me protonmail.com tutanota.com yandex.com mail.ru
  uol.com outlook.pt hotmail.pt sapo.pt live.co.uk hotmail.co.uk yahoo.co.uk gmail.co.uk
  oi.com.br zipmail.com.br pop.com.br superig.com.br
) );

my %TLD_FIX = (
    con => 'com', cmo => 'com', comm => 'com', coom => 'com', cpm => 'com', vom => 'com',
    xom => 'com', ocm => 'com', cm => 'com', om => 'com', 'co' => 'com', cim => 'com',
);

# Erros conhecidos que não seguem a regra de distância
my %EXACT = ( 'gmail.com.br' => 'gmail.com', 'gmail.br' => 'gmail.com', 'icloud.com.br' => 'icloud.com', 'outlook.br' => 'outlook.com' );

my %CACHE;

sub suggest {
    my ($domain) = @_;
    return if !defined $domain;
    $domain = lc $domain;
    $domain =~ s/\.+\z//;
    return if $domain eq '' || $REAL{$domain};
    return $CACHE{$domain} if exists $CACHE{$domain};
    %CACHE = () if keys %CACHE > 5000;
    return $CACHE{$domain} = _suggest($domain);
}

sub _suggest {
    my ($domain) = @_;
    return $EXACT{$domain} if $EXACT{$domain};

    # 1) terminação errada: x.con -> x.com, x.com.bt -> x.com.br
    my $fixed = $domain;
    $fixed =~ s/\.com\.(?:bt|be|vr|rb|b)\z/.com.br/;
    $fixed =~ s/\.([a-z]+)\z/'.' . ( $TLD_FIX{$1} \/\/ $1 )/e if $fixed !~ /\.com\.br\z/;
    if ( $fixed ne $domain ) {
        return $fixed if $REAL{$fixed};
        my $near = _nearest($fixed);
        return $near // $fixed;
    }

    # 2) parecido com um provedor popular
    return _nearest($domain);
}

sub _nearest {
    my ($domain) = @_;
    my ( $best, $bestd );
    for my $p (@POPULAR) {
        next if abs( length($p) - length($domain) ) > 2;
        my $d = distance( $domain, $p );
        next if $d == 0;
        my $max = length($p) <= 8 ? 1 : 2;
        next if $d > $max;
        ( $best, $bestd ) = ( $p, $d ) if !defined $bestd || $d < $bestd;
    }
    return $best;
}

# Damerau-Levenshtein (transposição conta 1)
sub distance {
    my ( $a, $b ) = @_;
    my @a = split //, $a;
    my @b = split //, $b;
    my @d;
    $d[$_][0] = $_ for 0 .. @a;
    $d[0][$_] = $_ for 0 .. @b;
    for my $i ( 1 .. @a ) {
        for my $j ( 1 .. @b ) {
            my $cost = $a[ $i - 1 ] eq $b[ $j - 1 ] ? 0 : 1;
            my $v = $d[ $i - 1 ][$j] + 1;
            $v = $d[$i][ $j - 1 ] + 1 if $d[$i][ $j - 1 ] + 1 < $v;
            $v = $d[ $i - 1 ][ $j - 1 ] + $cost if $d[ $i - 1 ][ $j - 1 ] + $cost < $v;
            if ( $i > 1 && $j > 1 && $a[ $i - 1 ] eq $b[ $j - 2 ] && $a[ $i - 2 ] eq $b[ $j - 1 ] ) {
                $v = $d[ $i - 2 ][ $j - 2 ] + 1 if $d[ $i - 2 ][ $j - 2 ] + 1 < $v;
            }
            $d[$i][$j] = $v;
        }
    }
    return $d[@a][@b];
}

1;
