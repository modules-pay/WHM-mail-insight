#!/usr/local/cpanel/3rdparty/bin/perl
# Mail Insight - coleta manual (o serviço mailinsightd já faz isso automaticamente)
#   mailinsight collect   ou   perl scripts/collect.pl [--quiet]

use strict;
use utf8;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/../lib";
binmode( STDOUT, ":encoding(UTF-8)" );
binmode( STDERR, ":encoding(UTF-8)" );
use MailInsight::Jobs ();

my $quiet = grep { $_ eq '--quiet' } @ARGV;
my $r     = eval { MailInsight::Jobs::collect() };
if ( !$r ) { print STDERR "Erro: $@"; exit 1; }
if ( $r->{skipped} ) { print "Outra coleta está em andamento.\n" if !$quiet; exit 0; }
printf( "Linhas: %d | Mensagens: %d | Entregas: %d | Alertas: %d | %ds\n", @$r{qw(lines messages deliveries alerts seconds)} ) if !$quiet;
