#!/usr/local/cpanel/3rdparty/bin/perl
# Mail Insight - importa o histórico dos logs rotacionados (exim_mainlog-*)
# Roda na instalação; pode rodar de novo: arquivos já importados são pulados.

use strict;
use utf8;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/../lib";
binmode( STDOUT, ":encoding(UTF-8)" );
binmode( STDERR, ":encoding(UTF-8)" );
use MailInsight::Jobs ();

$| = 1;
my $start = time;
my $r     = eval { MailInsight::Jobs::backfill( sub { print "Importando $_[0]...\n" } ) };
if ( !$r ) { print STDERR "Erro: $@"; exit 1; }
printf( "Arquivos: %d | Linhas: %d | Mensagens: %d | Entregas: %d | %ds\n", @$r{qw(files lines messages deliveries)}, time - $start );
