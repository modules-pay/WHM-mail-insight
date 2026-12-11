#!/usr/local/cpanel/3rdparty/bin/perl
# Mail Insight - mostra o JSON que a tela do cPanel recebe (diagnóstico)
#   perl scripts/cpanel-query.pl CONTA [periodo] [de] [ate]

use strict;
use warnings;
use FindBin ();
use lib "$FindBin::Bin/../lib";
use MailInsight::Util ();
use MailInsight::CPanel::Query ();

my ( $user, $period, $from, $to ) = @ARGV;
die "uso: $0 CONTA [24h|7d|30d|year|total|custom] [AAAA-MM-DD] [AAAA-MM-DD]\n" if !$user;
my $d = eval { MailInsight::CPanel::Query::build( $user, $period || '24h', $from, $to ) } || { ok => 0, error => "$@" };
print MailInsight::Util::json()->pretty->encode($d);
