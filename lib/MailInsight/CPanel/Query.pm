package MailInsight::CPanel::Query;

# Mail Insight - dados da tela do cPanel (rodando como root dentro do AdminBin)
#
# O nome da conta vem do AdminBin (o cPanel informa quem chamou), nunca do navegador.
# Devolve só os dados dessa conta, respeitando as opções definidas no WHM.

use strict;
use utf8;
use warnings;

use MailInsight::DB ();
use MailInsight::Settings ();
use MailInsight::Stats ();
use MailInsight::Actions ();
use MailInsight::Collector::Providers ();
use MailInsight::Typo ();
use MailInsight::Blocklist ();

sub _mask_addr {
    my ($a) = @_;
    return $a if !MailInsight::Settings::get_bool('cpanel_mask_rcpt') || $a !~ /\A(.+)(\@.+)\z/;
    my ( $l, $d ) = ( $1, $2 );
    return substr( $l, 0, length($l) > 2 ? 2 : 1 ) . '***' . $d;
}

sub _mask_typos {
    my ($rows) = @_;
    return [ map { { %$_, recipient => _mask_addr( $_->{recipient} ), fixed => _mask_addr( $_->{fixed} ) } } @$rows ];
}

# Desbloqueio pedido pelo próprio cliente (só endereços bloqueados a partir da conta dele)
sub unblock {
    my ( $user, $rcpt ) = @_;
    die "invalid user\n" if !defined $user || $user !~ /\A[a-z0-9_.\-]{1,32}\z/i;
    return { ok => 0, error => 'disabled' } if !MailInsight::Settings::get_bool('cpanel_enabled');
    return MailInsight::Blocklist::unblock( $rcpt, "$user (cPanel)", [$user] );
}

sub build {
    my ( $user, $period, $from, $to ) = @_;
    die "invalid user\n" if !defined $user || $user !~ /\A[a-z0-9_.\-]{1,32}\z/i;

    my $lang = MailInsight::Settings::get( 'language', 'pt_BR' );
    return { ok => 1, enabled => 0, language => $lang } if !MailInsight::Settings::get_bool('cpanel_enabled');

    my ($domain) = MailInsight::DB::dbh()->selectrow_array( 'SELECT main_domain FROM accounts WHERE cpuser = ?', undef, $user );
    my $st = MailInsight::Stats->new( [$user] );
    $period = MailInsight::Stats::valid_period($period);
    $st->set_range( $from, $to );

    my $summary = $st->summary_all($user);
    $summary->{custom} = $st->summary( 'custom', $user ) if $period eq 'custom';

    my $messages;
    if ( MailInsight::Settings::get_bool('cpanel_show_messages') ) {
        my $mask = MailInsight::Settings::get_bool('cpanel_mask_rcpt');
        $messages = [ map {
            my $to = $_->{recipient};
            if ( $mask && $to =~ /\A(.+)(\@.+)\z/ ) {
                my ( $l, $d ) = ( $1, $2 );
                $to = substr( $l, 0, length($l) > 2 ? 2 : 1 ) . '***' . $d;
            }
            my $fix;
            if ( ( $_->{status} eq 'failed' || $_->{status} eq 'refused' ) && $_->{recipient} =~ /\@([^@]+)\z/ ) {
                if ( my $sug = MailInsight::Typo::suggest($1) ) { ( $fix = $to ) =~ s/\@[^@]+\z/\@$sug/; }
            }
            {
                ts => $_->{ts} + 0, from => $_->{mailbox} // $_->{sender}, to => $to, provider => $_->{provider}, status => $_->{status}, typo => $fix,
                error => defined $_->{error} ? substr( $_->{error}, 0, 160 ) : undef, source => $_->{source},
                subject => defined $_->{subject} ? substr( $_->{subject}, 0, 100 ) : undef,
            }
        } @{ $st->last_deliveries( $user, 50 ) } ];
    }

    my $limits = MailInsight::Actions::limits($user);
    return {
        ok           => 1,
        enabled      => 1,
        language     => $lang,
        user         => $user,
        domain       => $domain,
        period       => $period,
        from         => $st->range_from,
        to           => $st->range_to,
        summary      => $summary,
        series       => $st->series( $period, $user ),
        providers    => $st->by_dim( 'provider', $period, $user, 50 ),
        mailboxes    => $st->by_dim( 'mailbox',  $period, $user, 100 ),
        sources      => $st->by_dim( 'source',   $period, $user ),
        scripts      => MailInsight::Settings::get_bool('cpanel_show_scripts') ? $st->by_dim( 'script', $period, $user, 50 ) : undef,
        domains      => $st->top_domains( $user, 30, 15 ),
        messages     => $messages,
        limit        => { effective => $limits->{effective}, last_hour => $st->last_hour_count($user) },
        outgoing     => MailInsight::Actions::outgoing_status($user),
        labels       => MailInsight::Collector::Providers::labels(),
        last_collect => MailInsight::Settings::get_int('last_collect'),
        typos        => _mask_typos( $st->typo_recipients( $user, 30 ) ),
        discarded_24h => $st->discarded_count( $user, 86400 ),
        blocked      => [ map { { recipient => _mask_addr( $_->{recipient} ), reason => ( split /:/, ( $_->{reason} // 'hard' ) )[0],
                    blocked_at => $_->{blocked_at}, expires_at => $_->{expires_at} } } @{ MailInsight::Blocklist::list( cpuser => $user, limit => 200 ) } ],
        can_unblock  => MailInsight::Settings::get_bool('cpanel_mask_rcpt') ? 0 : 1,
    };
}

1;
