#!/usr/local/cpanel/3rdparty/bin/perl
# Mail Insight - comandos de bloqueio de destinatários, Exim e limpeza da fila
#   (chamado pelo comando "mailinsight")

use strict;
use utf8;
use warnings;

use FindBin ();
use lib "$FindBin::Bin/../lib";

use MailInsight::DB ();
use MailInsight::Settings ();
use MailInsight::Blocklist ();
use MailInsight::Exim ();

binmode STDOUT, ':encoding(UTF-8)';
binmode STDERR, ':encoding(UTF-8)';
my ( $cmd, @args ) = map { utf8::decode( my $x = $_ ); $x } @ARGV;
$cmd //= '';

if ( $cmd eq 'exim' ) {
    require MailInsight::Exim;
    my $op = $args[0] // 'status';
    if ( $op eq 'enable' ) {
        MailInsight::Settings::set( 'exim_integration', '1' );
        my $r = MailInsight::Exim::enable();
        print $r->{ok} ? "Integração ativada. Autoteste: " . ( $r->{selftest} ? "ok" : "FALHOU" ) . "\n" : "Erro: $r->{error}\n";
        exit( $r->{ok} ? 0 : 1 );
    }
    if ( $op eq 'disable' ) {
        MailInsight::Settings::set( 'exim_integration', '0' );
        my $r = MailInsight::Exim::disable();
        print $r->{ok} ? "Integração desativada (o Exim não consulta mais a lista).\n" : "Erro: $r->{error}\n";
        exit( $r->{ok} ? 0 : 1 );
    }
    my $s = MailInsight::Exim::status();
    my $t = MailInsight::Exim::selftest();
    printf "Configurado em %s: %s\n", $MailInsight::Exim::LOCAL, $s->{configured} ? 'sim' : 'não';
    printf "Ativo no %s:       %s\n", $MailInsight::Exim::CONF, $s->{active} ? 'sim' : 'não';
    printf "Autoteste (exim -bt): %s\n", $t->{ok} ? 'ok, o Exim recusa os endereços da lista' : 'não recusou';
    printf "Lista: %s (%d endereço(s))\n", $MailInsight::Blocklist::FILE, scalar @{ MailInsight::Blocklist::list() };
    printf "Bloqueio automático: %s\n", MailInsight::Settings::get_bool('block_enabled') ? 'ligado' : 'desligado';
    exit( $s->{active} ? 0 : 1 );
}
if ( $cmd eq 'blocked' ) {
    my $rows = MailInsight::Blocklist::list();
    print "Nenhum destinatário bloqueado.\n" if !@$rows;
    for my $r (@$rows) {
        my @t = localtime $r->{blocked_at};
        printf "%-40s %-14s %04d-%02d-%02d  %s\n", $r->{recipient}, $r->{cpuser} // '-', $t[5] + 1900, $t[4] + 1, $t[3], substr( $r->{reason} // '', 0, 60 );
    }
    exit 0;
}
if ( $cmd eq 'block' ) {
    die "uso: mailinsight block ENDERECO [CONTA]\n" if !$args[0];
    my $r = MailInsight::Blocklist::block( $args[0], $args[1], 'root (CLI)' );
    print $r->{ok} ? "Bloqueado.\n" : "Erro: $r->{error}\n";
    exit( $r->{ok} ? 0 : 1 );
}
if ( $cmd eq 'unblock' ) {
    die "uso: mailinsight unblock ENDERECO\n" if !$args[0];
    my $r = MailInsight::Blocklist::unblock( $args[0], 'root (CLI)' );
    print $r->{ok} ? "Desbloqueado.\n" : "Erro: $r->{error}\n";
    exit( $r->{ok} ? 0 : 1 );
}
if ( $cmd eq 'queue-clean' ) {
    require MailInsight::Queue;
    my $c = MailInsight::Queue::autoclean();
    MailInsight::Settings::set( 'queue_last_clean', time );
    printf "Endereços bloqueados: %d | antigas (> %d h): %d | avisos de erro congelados apagados: %d\n",
      $c->{blocked} // 0, MailInsight::Settings::get_int( 'queue_max_age_hours', 48 ), $c->{age} // 0, $c->{frozen_bounce} // 0;
    exit 0;
}
die "comando desconhecido\n";
