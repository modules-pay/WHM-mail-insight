package MailInsight::Collector::Aggregator;

# Mail Insight - acumula contadores em memória e grava nos agregados
# (hora, dia, mês e total) com UPSERT, dentro da transação do coletor.
# Dimensões: all (total da conta), provider, mailbox, source, script.

use strict;
use utf8;
use warnings;

use MailInsight::Util ();

my %IDX = ( delivered => 0, deferred => 1, failed => 2 );

sub new { return bless { h => {}, d => {}, m => {}, t => {}, dayc => {} }, shift }

sub add {
    my ( $self, $ts, $cpuser, $status, $dims ) = @_;
    my $i = $IDX{$status};
    return if !defined $i;

    my $hour = int( $ts / 3600 ) * 3600;
    my ( $day, $month ) = @{ $self->{dayc}{$hour} //= [ MailInsight::Util::ymd($ts), MailInsight::Util::ym($ts) ] };

    my @pairs = ( [ 'all', '' ] );
    for my $k (qw(provider mailbox source script)) {
        push @pairs, [ $k, substr( $dims->{$k}, 0, 255 ) ] if defined $dims->{$k};
    }
    for my $p (@pairs) {
        my $k = join( "\x1f", $cpuser, @$p );
        $self->{h}{"$hour\x1f$k"}[$i]++;
        $self->{d}{"$day\x1f$k"}[$i]++;
        $self->{m}{"$month\x1f$k"}[$i]++;
        my $t = $self->{t}{$k} //= [ 0, 0, 0, $ts, $ts ];
        $t->[$i]++;
        $t->[3] = $ts if $ts < $t->[3];
        $t->[4] = $ts if $ts > $t->[4];
    }
    return;
}

sub is_empty { return !%{ $_[0]{t} } }

sub flush {
    my ( $self, $dbh ) = @_;
    return if $self->is_empty;
    _bucket( $dbh, 'agg_hourly',  'bucket', $self->{h} );
    _bucket( $dbh, 'agg_daily',   'day',    $self->{d} );
    _bucket( $dbh, 'agg_monthly', 'month',  $self->{m} );

    my $sth = $dbh->prepare(q{
        INSERT INTO totals (cpuser, dim, dim_value, delivered, deferred, failed, first_ts, last_ts)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(cpuser, dim, dim_value) DO UPDATE SET
            delivered = delivered + excluded.delivered,
            deferred  = deferred  + excluded.deferred,
            failed    = failed    + excluded.failed,
            first_ts  = MIN(COALESCE(first_ts, excluded.first_ts), excluded.first_ts),
            last_ts   = MAX(COALESCE(last_ts, excluded.last_ts), excluded.last_ts)
    });
    while ( my ( $k, $v ) = each %{ $self->{t} } ) {
        my ( $u, $dim, $val ) = split /\x1f/, $k, 3;
        $sth->execute( $u, $dim, $val // '', $v->[0] // 0, $v->[1] // 0, $v->[2] // 0, $v->[3], $v->[4] );
    }
    $self->{$_} = {} for qw(h d m t);
    $self->{dayc} = {} if keys %{ $self->{dayc} } > 2000;
    return;
}

sub _bucket {
    my ( $dbh, $table, $col, $data ) = @_;
    my $sth = $dbh->prepare(qq{
        INSERT INTO $table ($col, cpuser, dim, dim_value, delivered, deferred, failed)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT($col, cpuser, dim, dim_value) DO UPDATE SET
            delivered = delivered + excluded.delivered,
            deferred  = deferred  + excluded.deferred,
            failed    = failed    + excluded.failed
    });
    while ( my ( $k, $v ) = each %$data ) {
        my ( $b, $u, $dim, $val ) = split /\x1f/, $k, 4;
        $sth->execute( $b, $u, $dim, $val // '', $v->[0] // 0, $v->[1] // 0, $v->[2] // 0 );
    }
    return;
}

1;
