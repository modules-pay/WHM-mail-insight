package MailInsight::UI::Lang;

# Mail Insight - traduções (pt_BR padrão, en, es) em share/lang/*.json
# Uso: t('chave', n => 5)  -> substitui {n}

use strict;
use utf8;
use warnings;

use MailInsight ();
use MailInsight::Util ();

our %LANGS = ( pt_BR => 'Português', en => 'English', es => 'Español' );
our @ORDER = qw(pt_BR en es);

my $CODE = 'pt_BR';
my ( %STR, %FALLBACK );
my $DIR;

sub set_dir { $DIR = $_[0]; return }

sub init {
    my ($code) = @_;
    $code = 'pt_BR' if !defined $code || !$LANGS{$code};
    $CODE     = $code;
    %FALLBACK = %{ _load('pt_BR') };
    %STR      = $code eq 'pt_BR' ? %FALLBACK : %{ _load($code) };
    return;
}

sub code { return $CODE }

sub t {
    my ( $key, %vars ) = @_;
    init($CODE) if !%FALLBACK;
    my $s = exists $STR{$key} ? $STR{$key} : exists $FALLBACK{$key} ? $FALLBACK{$key} : $key;
    $s =~ s/\{(\w+)\}/exists $vars{$1} ? $vars{$1} : "{$1}"/ge if %vars;
    return $s;
}

sub has { return exists $STR{ $_[0] } || exists $FALLBACK{ $_[0] } }

sub _load {
    my ($code) = @_;
    my $dir = $DIR || MailInsight::share_dir() . '/lang';
    open( my $fh, '<:raw', "$dir/$code.json" ) or return {};
    local $/;
    my $raw = <$fh>;
    close $fh;
    my $d = MailInsight::Util::json_decode($raw);
    return ref $d eq 'HASH' ? $d : {};
}

1;
