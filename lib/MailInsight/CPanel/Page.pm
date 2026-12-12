package MailInsight::CPanel::Page;

# Mail Insight - tela do cliente no cPanel
#
# Recebe os dados da UAPI (MailInsight::get_stats) e monta o HTML.
# Não acessa banco nem arquivos do sistema: roda como o usuário da conta.

use strict;
use utf8;
use warnings;

use POSIX ();
use MailInsight::UI::Lang ();
use MailInsight::UI::Html qw(e t num pct url);

my @PERIODS = qw(24h 7d 30d year total);

sub new {
    my ( $class, $data, $base ) = @_;
    return bless { d => $data, base => $base || 'index.live.pl' }, $class;
}

sub _url {
    my ( $self, %p ) = @_;
    my $d = $self->{d};
    if ( ( $p{period} // $d->{period} // '' ) eq 'custom' ) {
        $p{period} = 'custom';
        $p{from} //= $d->{from};
        $p{to}   //= $d->{to};
    }
    return url( $self->{base}, map { $_ => $p{$_} } sort keys %p );
}

sub render {
    my ($self) = @_;
    my $d = $self->{d};
    return '<div class="mi"><div class="flash info">' . e( t('cpanel_disabled') ) . '</div></div>' if !$d->{enabled};
    my $period = $d->{period};
    my $labels = $d->{labels} || {};

    my $h = '<div class="mi" data-locale="' . MailInsight::UI::Html::locale() . '">';
    $h .= '<div class="flash bad">✕ ' . e( t('cpanel_suspended') ) . '</div>' if ( $d->{outgoing} // '' ) eq 'suspended';
    $h .= '<div class="flash bad">⏸ ' . e( t('cpanel_hold') ) . '</div>'      if ( $d->{outgoing} // '' ) eq 'hold';

    # Filtro
    $h .= '<div class="filters"><span class="seg">';
    for my $p (@PERIODS) {
        $h .= '<a href="' . e( url( $self->{base}, period => $p ) ) . '"' . ( $p eq $period ? ' class="on"' : '' ) . '>' . e( MailInsight::UI::Html::period_label($p) ) . '</a>';
    }
    $h .= '</span><form method="get" action="' . e( $self->{base} ) . '" class="row-actions"><input type="hidden" name="period" value="custom">'
      . '<input type="date" name="from" value="' . e( $d->{from} ) . '"> – <input type="date" name="to" value="' . e( $d->{to} ) . '">'
      . '<button class="btn' . ( $period eq 'custom' ? ' primary' : '' ) . '">' . e( t('period_custom') ) . '</button></form>'
      . '<small class="muted">' . e( t('last_collect') ) . ': ' . e( $d->{last_collect} ? MailInsight::UI::Html::ago( $d->{last_collect} ) : t('never') ) . '</small></div>';

    # Cards
    $h .= '<div class="cards">';
    for my $p ( @PERIODS, ( $period eq 'custom' ? 'custom' : () ) ) {
        my $s     = $d->{summary}{$p} || { sent => 0, failed => 0, deferred => 0 };
        my $inner = '<div class="k">' . e( MailInsight::UI::Html::period_label($p) ) . '</div><div class="v">' . num( $s->{sent} ) . '</div>'
          . '<div class="s">' . e( t('failed_short') ) . ' ' . num( $s->{failed} ) . ' (' . pct( $s->{failed}, $s->{sent} ) . ') · '
          . e( t('deferred_short') ) . ' ' . num( $s->{deferred} ) . '</div>';
        $h .= $p eq 'custom' ? qq{<div class="card on">$inner</div>}
          : '<a class="card' . ( $p eq $period ? ' on' : '' ) . '" style="text-decoration:none;color:inherit" href="' . e( url( $self->{base}, period => $p ) ) . qq{">$inner</a>};
    }
    $h .= '</div>';

    # Limite por hora + origem
    my $eff  = $d->{limit}{effective} || 0;
    my $used = $d->{limit}{last_hour} || 0;
    my $pu   = $eff > 0 ? ( $used * 100 / $eff > 100 ? 100 : $used * 100 / $eff ) : 0;
    my $mc   = $pu >= 90 ? ' bad' : $pu >= 70 ? ' warn' : '';
    my @src  = map { { label => MailInsight::UI::Html::source( $_->{value} ), value => $_->{sent} } } @{ $d->{sources} || [] };
    $h .= '<div class="grid2"><div class="panel"><h2>' . e( t('hourly_limit') ) . '</h2>'
      . '<div>' . e( t( 'last_hour_usage', n => num($used), limit => $eff > 0 ? num($eff) : t('unlimited') ) ) . '</div>'
      . ( $eff > 0 ? sprintf( '<div class="meter%s"><div style="width:%.1f%%"></div></div>', $mc, $pu ) : '' )
      . '<small class="muted">' . e( t('cpanel_limit_help') ) . '</small></div>'
      . '<div class="panel"><h2>' . e( t('by_source') ) . '</h2>' . MailInsight::UI::Html::chart_hbars( \@src ) . '</div></div><br>';

    $h .= '<div class="panel"><h2>' . e( t('chart_volume') ) . '</h2>' . MailInsight::UI::Html::chart_bars( $d->{series} || [] ) . '</div>';

    my @prov = map { { label => MailInsight::UI::Html::provider( $_->{value}, $labels ), value => $_->{sent} } } @{ $d->{providers} || [] };
    my @doms = map { { label => $_->{value}, value => $_->{sent} + $_->{deferred} } } @{ $d->{domains} || [] };
    $h .= '<div class="grid2"><div class="panel"><div class="top" style="margin-bottom:8px"><h2 style="margin:0">' . e( t('by_provider') ) . '</h2>'
      . '<a class="btn sm" href="' . e( $self->_url( export => 'provider' ) ) . '">⤓ CSV</a></div>' . MailInsight::UI::Html::chart_hbars( \@prov, 12 ) . '</div>'
      . '<div class="panel"><h2>' . e( t('top_domains') ) . '</h2>' . MailInsight::UI::Html::chart_hbars( \@doms, 12 ) . '</div></div><br>';

    $h .= '<div class="panel"><div class="top" style="margin-bottom:8px"><h2 style="margin:0">' . e( t('by_mailbox') ) . '</h2>'
      . '<div class="row-actions"><a class="btn sm" href="../email_accounts/index.html">' . e( t('manage_mailboxes') ) . '</a>'
      . '<a class="btn sm" href="' . e( $self->_url( export => 'mailbox' ) ) . '">⤓ CSV</a></div></div>'
      . $self->_table( $d->{mailboxes} || [], t('col_mailbox'), sub { e( $_[0] ) } )
      . '<p class="muted"><small>' . e( t('cpanel_mailbox_help') ) . '</small></p></div>';

    if ( ref $d->{scripts} eq 'ARRAY' && @{ $d->{scripts} } ) {
        $h .= '<div class="panel"><h2>' . e( t('by_script') ) . '</h2><p class="muted"><small>' . e( t('cpanel_script_help') ) . '</small></p>'
          . $self->_table( $d->{scripts}, t('col_script_dir'), sub { '<span class="mono">' . e( $_[0] ) . '</span>' } ) . '</div>';
    }

    if ( my $f = $d->{flash} ) {
        $h .= $f->{ok} ? '<div class="flash ok">✓ ' . e( t('done_unblock') ) . '</div>' : '<div class="flash bad">✕ ' . e( $f->{error} // t('error') ) . '</div>';
    }
    if ( $d->{discarded_24h} ) {
        $h .= '<div class="flash bad">⛔ ' . e( t( 'cpanel_discarded_24h', n => num( $d->{discarded_24h} ) ) ) . '</div>';
    }
    if ( ref $d->{typos} eq 'ARRAY' && @{ $d->{typos} } ) {
        $h .= '<div class="panel"><h2>⚠ ' . e( t('typo_title') ) . '</h2><p class="muted"><small>' . e( t('cpanel_typo_help') ) . '</small></p>'
          . '<div class="scroll"><table class="t"><thead><tr><th>' . e( t('col_to') ) . '</th><th>' . e( t('col_suggestion') ) . '</th>'
          . '<th class="n">' . e( t('col_attempts') ) . '</th><th>' . e( t('col_last') ) . '</th></tr></thead><tbody>';
        for my $r ( @{ $d->{typos} } ) {
            $h .= '<tr><td class="mono">' . e( $r->{recipient} ) . '</td><td class="mono"><strong>' . e( $r->{fixed} ) . '</strong></td>'
              . '<td class="n">' . num( $r->{attempts} ) . '</td><td>' . e( MailInsight::UI::Html::datetime( $r->{last_ts} ) ) . '</td></tr>';
        }
        $h .= '</tbody></table></div></div>';
    }

    if ( ref $d->{blocked} eq 'ARRAY' && @{ $d->{blocked} } ) {
        $h .= '<div class="panel"><h2>⛔ ' . e( t('blocked_title') ) . ' <small class="muted">(' . num( scalar @{ $d->{blocked} } ) . ')</small></h2>'
          . '<p class="muted"><small>' . e( t('cpanel_blocked_help') ) . '</small></p>'
          . '<div class="scroll"><table class="t"><thead><tr><th>' . e( t('col_to') ) . '</th><th>' . e( t('col_reason') ) . '</th>'
          . '<th>' . e( t('col_blocked_at') ) . '</th><th>' . e( t('col_expires') ) . '</th>' . ( $d->{can_unblock} ? '<th></th>' : '' ) . '</tr></thead><tbody>';
        for my $r ( @{ $d->{blocked} } ) {
            my $label = $r->{reason} eq 'typo' ? t('block_reason_typo') : $r->{reason} eq 'manual' ? t('block_reason_manual') : t('block_reason_hard');
            $h .= '<tr><td class="mono">' . e( $r->{recipient} ) . '</td><td>' . e($label) . '</td><td>' . e( MailInsight::UI::Html::datetime( $r->{blocked_at} ) ) . '</td>'
              . '<td>' . e( $r->{expires_at} ? MailInsight::UI::Html::datetime( $r->{expires_at} ) : t('block_no_expiry') ) . '</td>';
            if ( $d->{can_unblock} ) {
                $h .= '<td><form method="post" action="index.live.pl" data-confirm="' . e( t( 'cpanel_confirm_unblock', rcpt => $r->{recipient} ) ) . '">'
                  . '<input type="hidden" name="do" value="unblock"><input type="hidden" name="recipient" value="' . e( $r->{recipient} ) . '">'
                  . '<button class="btn sm">' . e( t('btn_unblock_rcpt') ) . '</button></form></td>';
            }
            $h .= '</tr>';
        }
        $h .= '</tbody></table></div></div>';
    }

    if ( ref $d->{messages} eq 'ARRAY' ) {
        $h .= '<div class="panel"><h2>' . e( t('last_messages') ) . '</h2>';
        if ( !@{ $d->{messages} } ) { $h .= MailInsight::UI::Html::empty( t('no_messages') ); }
        else {
            $h .= '<div class="scroll"><table class="t"><thead><tr><th>' . e( t('col_date') ) . '</th><th>' . e( t('col_from') ) . '</th>'
              . '<th>' . e( t('col_to') ) . '</th><th>' . e( t('col_provider') ) . '</th><th>' . e( t('col_status') ) . '</th><th>' . e( t('col_subject') ) . '</th></tr></thead><tbody>';
            for my $m ( @{ $d->{messages} } ) {
                $h .= '<tr><td style="white-space:nowrap">' . e( MailInsight::UI::Html::datetime( $m->{ts} ) ) . '</td>'
                  . '<td>' . e( $m->{from} ) . '<br><small class="muted">' . e( MailInsight::UI::Html::source( $m->{source} ) ) . '</small></td>'
                  . '<td>' . e( $m->{to} ) . ( $m->{typo} ? '<br><span class="tag tag-warn">' . e( t( 'typo_suggest', fixed => $m->{typo} ) ) . '</span>' : '' ) . '</td><td>' . e( MailInsight::UI::Html::provider( $m->{provider}, $labels ) ) . '</td>'
                  . '<td>' . MailInsight::UI::Html::status_tag( $m->{status} ) . ( $m->{error} ? '<br><small class="muted">' . e( $m->{error} ) . '</small>' : '' ) . '</td>'
                  . '<td>' . e( $m->{subject} ) . '</td></tr>';
            }
            $h .= '</tbody></table></div>';
        }
        $h .= '</div>';
    }

    $h .= '<p class="muted"><small>' . e( t('count_note') ) . '</small></p><div class="footer"><span class="seg">';
    for my $code (@MailInsight::UI::Lang::ORDER) {
        $h .= '<a href="' . e( $self->_url( lang => $code ) ) . '"' . ( MailInsight::UI::Lang::code() eq $code ? ' class="on"' : '' ) . '>'
          . e( $MailInsight::UI::Lang::LANGS{$code} ) . '</a>';
    }
    return $h . '</span></div></div>';
}

sub _table {
    my ( $self, $rows, $first, $label ) = @_;
    return MailInsight::UI::Html::empty( t('no_data_period') ) if !@$rows;
    my $total = 0;
    $total += $_->{sent} for @$rows;
    my $h = '<div class="scroll"><table class="t"><thead><tr><th data-sort>' . e($first) . '</th><th class="n" data-sort>' . e( t('col_sent') ) . '</th><th class="n">%</th>'
      . '<th class="n" data-sort>' . e( t('status_delivered') ) . '</th><th class="n" data-sort>' . e( t('status_failed') ) . '</th>'
      . '<th class="n" data-sort>' . e( t('status_deferred') ) . '</th></tr></thead><tbody>';
    for my $r (@$rows) {
        $h .= '<tr><td>' . $label->( $r->{value} ) . qq{</td><td class="n" data-v="$r->{sent}">} . num( $r->{sent} ) . '</td><td class="n">' . pct( $r->{sent}, $total ) . '</td>'
          . qq{<td class="n" data-v="$r->{delivered}">} . num( $r->{delivered} ) . qq{</td><td class="n" data-v="$r->{failed}">} . num( $r->{failed} ) . '</td>'
          . qq{<td class="n" data-v="$r->{deferred}">} . num( $r->{deferred} ) . '</td></tr>';
    }
    return $h . '</tbody></table></div>';
}

sub csv {
    my ( $self, $dim ) = @_;
    my $d      = $self->{d};
    my $rows   = $dim eq 'provider' ? $d->{providers} : $d->{mailboxes};
    my $labels = $d->{labels} || {};
    my $line   = sub { join( ';', map { my $v = $_ // ''; $v =~ /[;"\n]/ ? '"' . ( $v =~ s/"/""/gr ) . '"' : $v } @_ ) . "\r\n" };
    my $csv    = "\x{FEFF}" . $line->( t("col_$dim"), t('col_sent'), t('status_delivered'), t('status_failed'), t('status_deferred') );
    for my $r ( @{ $rows || [] } ) {
        $csv .= $line->( $dim eq 'provider' ? MailInsight::UI::Html::provider( $r->{value}, $labels ) : $r->{value}, @$r{qw(sent delivered failed deferred)} );
    }
    return $csv;
}

1;
