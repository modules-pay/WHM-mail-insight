package MailInsight::Settings;

# Mail Insight - configurações (tabela settings), com cache por processo

use strict;
use utf8;
use warnings;

use MailInsight::DB ();

my $CACHE;

sub all {
    if ( !$CACHE ) {
        my $rows = MailInsight::DB::dbh()->selectall_arrayref('SELECT key, value FROM settings');
        $CACHE = { map { $_->[0] => ( defined $_->[1] ? $_->[1] : '' ) } @$rows };
    }
    return $CACHE;
}

sub get {
    my ( $key, $default ) = @_;
    my $all = all();
    return exists $all->{$key} ? $all->{$key} : ( defined $default ? $default : '' );
}

sub get_int {
    my ( $key, $default ) = @_;
    $default = 0 if !defined $default;
    my $v = get( $key, $default );
    return ( defined $v && $v =~ /\A-?\d+\z/ ) ? $v + 0 : $default;
}

sub get_bool { return get( $_[0], '0' ) eq '1' ? 1 : 0 }

sub set {
    my ( $key, $value ) = @_;
    MailInsight::DB::dbh()->do(
        'INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value',
        undef, $key, $value
    );
    $CACHE->{$key} = $value if $CACHE;
    return;
}

sub clear_cache { undef $CACHE; return }

1;
