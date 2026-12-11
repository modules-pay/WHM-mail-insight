#!/usr/local/cpanel/3rdparty/bin/perl
# Mail Insight - tarefas diárias (o serviço já roda isso uma vez por dia)
#   retenção, listas negras, SPF/DKIM/DMARC, VACUUM aos domingos

use strict;
use utf8;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/../lib";
binmode( STDOUT, ":encoding(UTF-8)" );
binmode( STDERR, ":encoding(UTF-8)" );
use MailInsight::Jobs ();

my $quiet = grep { $_ eq '--quiet' } @ARGV;
my $ok    = eval { MailInsight::Jobs::daily( $quiet ? undef : sub { print "$_[0]\n" } ); 1 };
if ( !$ok ) { print STDERR "Erro: $@"; exit 1; }
