package MailInsight::Jobs;

# Mail Insight - rotinas executadas pelo serviço (mailinsightd) e pela linha de comando
#
#   collect()   lê o exim_mainlog e roda os alertas
#   backfill()  importa os logs rotacionados (histórico)
#   daily()     retenção, listas negras, SPF/DKIM/DMARC e VACUUM semanal

use strict;
use utf8;
use warnings;

use MailInsight ();
use MailInsight::DB ();
use MailInsight::Settings ();
use MailInsight::Util ();
use MailInsight::Collector::Collector ();
use MailInsight::Collector::LogReader ();
use MailInsight::Collector::Accounts ();
use MailInsight::Alerts ();
use MailInsight::Reputation ();
use MailInsight::UI::Lang ();

sub collect {
    my (%opt) = @_;
    my $lock = MailInsight::Util::lock('collector') or return { skipped => 1 };
    my $start = time;
    my $c     = MailInsight::Collector::Collector->new;
    my $ok    = eval {
        MailInsight::Collector::LogReader->new( $c, $MailInsight::EXIM_LOG )->run;
        $c->finish;
        1;
    };
    if ( !$ok ) {
        my $err = $@ || 'erro';
        $err =~ s/\s+\z//;
        eval { MailInsight::DB::dbh()->rollback if !MailInsight::DB::dbh()->{AutoCommit} };
        MailInsight::Settings::set( 'last_collect_error', time . " $err" );
        die "$err\n";
    }
    MailInsight::Settings::set( 'last_collect', time );
    my $blocked = eval { require MailInsight::Blocklist; MailInsight::Blocklist::update( accounts => $c->accounts ) } || [];
    MailInsight::Util::log_msg("erro no bloqueio de destinatários: $@") if $@;
    my $alerts = MailInsight::Settings::get_bool('alerts_enabled') ? MailInsight::Alerts::detect() : [];
    return { %{ $c->stats }, alerts => scalar @$alerts, blocked => scalar @$blocked, seconds => time - $start };
}

sub queue_clean {
    return {} if !MailInsight::Settings::get_bool('queue_clean_enabled');
    my $lock = MailInsight::Util::lock('queue') or return {};
    require MailInsight::Queue;
    my $r = MailInsight::Queue::autoclean();
    MailInsight::Settings::set( 'queue_last_clean', time );
    return $r;
}

sub backfill {
    my ($progress) = @_;
    my $lock  = MailInsight::Util::lock('collector') or die "O coletor está rodando. Tente de novo em alguns minutos.\n";
    my $c     = MailInsight::Collector::Collector->new;
    my $files = MailInsight::Collector::LogReader->new( $c, $MailInsight::EXIM_LOG )->backfill($progress);
    $c->finish;
    return { %{ $c->stats }, files => $files };
}

sub daily {
    my ($say) = @_;
    $say ||= sub { };
    my $lock = MailInsight::Util::lock('daily') or return;
    my $dbh  = MailInsight::DB::dbh();
    MailInsight::UI::Lang::init( MailInsight::Settings::get( 'language', 'pt_BR' ) );

    my $max = sub { my ( $k, $min, $def ) = @_; my $v = MailInsight::Settings::get_int( $k, $def ); return $v < $min ? $min : $v };
    my $events = $max->( 'retention_events', 7,  90 );
    my $hourly = $max->( 'retention_hourly', 2,  30 );
    my $daily  = $max->( 'retention_daily',  60, 730 );
    my $now    = time;

    MailInsight::DB::txn( sub {
        my ($d) = @_;
        $d->do( 'DELETE FROM deliveries WHERE ts < ?', undef, $now - $events * 86400 );
        $d->do( 'DELETE FROM messages WHERE ts < ?',   undef, $now - $events * 86400 );
        $d->do( 'DELETE FROM agg_hourly WHERE bucket < ?', undef, $now - $hourly * 86400 );
        $d->do( 'DELETE FROM agg_daily WHERE day < ?', undef, MailInsight::Util::ymd( $now - $daily * 86400 ) );
        $d->do( 'DELETE FROM alerts WHERE ts < ?',      undef, $now - 180 * 86400 );
        $d->do( 'DELETE FROM actions_log WHERE ts < ?', undef, $now - 365 * 86400 );
    } );
    $say->('Retenção aplicada.');

    MailInsight::Collector::Accounts->new( force => 1 );

    if ( MailInsight::Settings::get_bool('rbl_enabled') ) {
        my $listed  = MailInsight::Reputation::run_rbl();
        my %known   = map { $_ => 1 } @{ MailInsight::Util::json_decode( MailInsight::Settings::get( 'rbl_last_listed', '[]' ) ) || [] };
        my @current = map { "$_->{ip}\@$_->{zone}" } @$listed;
        my @alerts;
        for my $l (@$listed) {
            next if $known{"$l->{ip}\@$l->{zone}"};
            push @alerts, MailInsight::Alerts::external( 'rbl_listed', 'critical',
                MailInsight::UI::Lang::t( 'alert_msg_rbl', ip => $l->{ip}, zone => $l->{zone} ) );
        }
        if ( @alerts && MailInsight::Alerts::send_email( \@alerts ) ) {
            $dbh->do( 'UPDATE alerts SET emailed = 1 WHERE id IN (' . join( ',', map { int $_->{id} } @alerts ) . ')' );
        }
        MailInsight::Settings::set( 'rbl_last_listed', MailInsight::Util::json_encode( \@current ) );
        $say->( 'Listas negras: ' . scalar(@$listed) . ' listagem(ns).' );
    }

    if ( MailInsight::Settings::get_bool('dns_auth_enabled') ) {
        my $n = MailInsight::Reputation::run_dns_batch();
        $say->("SPF/DKIM/DMARC: $n domínio(s) verificados.");
    }

    if ( ( localtime $now )[6] == 0 ) {
        $dbh->do('VACUUM');
        $say->('VACUUM concluído.');
    }
    MailInsight::Settings::set( 'last_daily', MailInsight::Util::ymd($now) );
    return 1;
}

1;
