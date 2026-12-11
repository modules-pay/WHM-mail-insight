package Cpanel::API::MailInsight;

# Mail Insight - UAPI para o plugin do cPanel
# Instalado em: /usr/local/cpanel/Cpanel/API/MailInsight.pm
#
#   uapi MailInsight get_stats period=24h
#   uapi MailInsight get_stats period=custom from=2026-12-01 to=2026-12-11
#
# Só funciona para contas com a feature "mailinsight" liberada no Feature Manager.

use strict;
use warnings;

our $VERSION = '1.0.0';

use Cpanel::AdminBin::Call ();

our %API = (
    get_stats => { needs_feature => 'mailinsight' },
);

sub get_stats {
    my ( $args, $result ) = @_;

    my $period = $args->get('period') // '24h';
    my $from   = $args->get('from')   // '';
    my $to     = $args->get('to')     // '';

    $period = '24h' if $period !~ /\A(?:24h|7d|30d|year|total|custom)\z/;
    $from   = ''    if $from   !~ /\A\d{4}-\d{2}-\d{2}\z/;
    $to     = ''    if $to     !~ /\A\d{4}-\d{2}-\d{2}\z/;

    my $data = eval { Cpanel::AdminBin::Call::call( 'MailInsight', 'Stats', 'GET_STATS', $period, $from, $to ) };
    if ( my $err = $@ ) {
        $err = "$err";
        $err =~ s/\s+\z//;
        $result->error( 'Mail Insight: [_1]', $err );
        return 0;
    }

    $result->data($data);
    return 1;
}

1;
