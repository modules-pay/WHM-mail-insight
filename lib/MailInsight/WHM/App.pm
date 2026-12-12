package MailInsight::WHM::App;

# Mail Insight - aplicação do WHM (roteamento, ações e telas)
#
# Páginas (GET ?page=):
#   dashboard | accounts | account | script | providers | queue | alerts | reputation | settings | export
# Ações (POST ?page=action, campo "do"):
#   outgoing | limit | queue_delete | script_block | script_unblock | password |
#   alert_resolve | rbl_run | dns_run | settings_save | rule_add | rule_delete | rule_toggle

use strict;
use utf8;
use warnings;

use MailInsight ();
use MailInsight::DB ();
use MailInsight::Settings ();
use MailInsight::Util ();
use MailInsight::Stats ();
use MailInsight::Actions ();
use MailInsight::Queue ();
use MailInsight::Alerts ();
use MailInsight::Reputation ();
use MailInsight::Blocklist ();
use MailInsight::Exim ();
use MailInsight::Collector::Accounts ();
use MailInsight::Collector::Providers ();
use MailInsight::UI::Lang ();
use MailInsight::UI::Html qw(e t num pct url);
use MailInsight::WHM::Request ();
use MailInsight::WHM::Acl ();

use constant BASE => 'index.cgi';

sub new {
    my ( $class, $req ) = @_;
    return bless { req => $req || MailInsight::WHM::Request->new, page => 'dashboard' }, $class;
}

sub run {
    my ($self) = @_;
    my $req = $self->{req};
    my $ok  = eval {
        MailInsight::DB::dbh();
        $self->{acl} = MailInsight::WHM::Acl->new;
        $self->_init_lang;

        if ( !$self->{acl}->allowed ) {
            $self->send_page( $self->layout( t('access_denied'), '<div class="flash bad">' . e( t('access_denied_text') ) . '</div>', 0 ) );
            return 1;
        }

        $self->{stats} = MailInsight::Stats->new( $self->{acl}->scope );
        $self->{stats}->set_range( $req->q('from') || undef, $req->q('to') || undef );
        $self->{labels} = MailInsight::Collector::Providers::labels();
        $self->{page}   = $req->q( 'page', 'dashboard' );

        if ( $self->{page} eq 'action' && $req->is_post ) { $self->handle_action; return 1; }
        if ( $self->{page} eq 'export' ) { $self->export; return 1; }

        my %pages = (
            accounts   => 'page_accounts',
            account    => 'page_account',
            script     => 'page_script',
            providers  => 'page_providers',
            queue      => 'page_queue',
            blocked    => 'page_blocked',
            alerts     => 'page_alerts',
            reputation => 'page_reputation',
            settings   => 'page_settings',
        );
        my $m = $pages{ $self->{page} } || 'page_dashboard';
        $m = 'denied' if ( $self->{page} eq 'reputation' || $self->{page} eq 'settings' ) && !$self->{acl}->root;
        $self->send_page( $self->layout( t('app_name'), $self->$m ) );
        1;
    };
    if ( !$ok ) {
        my $err = $@ || 'erro';
        $req->send( '<pre style="color:#a8282a">Mail Insight: ' . e($err) . '</pre>' );
    }
    return;
}

sub _init_lang {
    my ($self) = @_;
    my $req  = $self->{req};
    my $lang = $req->q('lang');
    if ( $lang ne '' && $MailInsight::UI::Lang::LANGS{$lang} ) { $req->set_cookie( 'mi_lang', $lang ); }
    else { $lang = $req->cookie('mi_lang') || MailInsight::Settings::get( 'language', 'pt_BR' ); }
    MailInsight::UI::Lang::init($lang);
    return;
}

sub period { my ($self) = @_; return MailInsight::Stats::valid_period( $self->{req}->q( 'period', '24h' ) ) }
sub denied { return '<div class="flash bad">' . e( t('access_denied_text') ) . '</div>' }

# ====================================================================== layout

sub layout {
    my ( $self, $title, $content, $nav ) = @_;
    $nav = 1 if !defined $nav;
    my $req = $self->{req};
    my $acl = $self->{acl};

    my @items = ( [ dashboard => 'nav_dashboard' ], [ accounts => 'nav_accounts' ], [ providers => 'nav_providers' ],
        [ queue => 'nav_queue' ], [ blocked => 'nav_blocked' ], [ alerts => 'nav_alerts' ] );
    push @items, [ reputation => 'nav_reputation' ], [ settings => 'nav_settings' ] if $acl && $acl->root;
    my $current = ( $self->{page} eq 'account' || $self->{page} eq 'script' ) ? 'accounts' : $self->{page};

    my $navhtml = '';
    if ($nav) {
        $navhtml = '<nav class="nav">';
        for my $it (@items) {
            my ( $p, $k ) = @$it;
            my $badge = '';
            if ( $p eq 'alerts' ) {
                my $open = $self->open_alerts_count;
                $badge = $open ? qq{ <span class="tag tag-bad">$open</span>} : '';
            }
            $navhtml .= '<a href="' . BASE . "?page=$p\"" . ( $current eq $p ? ' class="on"' : '' ) . '>' . e( t($k) ) . "$badge</a>";
        }
        $navhtml .= '</nav>';
    }

    my $langs  = '';
    my $params = $req->get_params;
    for my $code (@MailInsight::UI::Lang::ORDER) {
        my %p = ( %$params, lang => $code );
        $langs .= '<a href="' . e( url( BASE, map { $_ => $p{$_} } sort keys %p ) ) . '"'
          . ( MailInsight::UI::Lang::code() eq $code ? ' class="on"' : '' ) . '>' . e( $MailInsight::UI::Lang::LANGS{$code} ) . '</a>';
    }

    my $flash = '';
    if ( ( my $m = $req->q('ok') ) ne '' ) {
        $flash .= '<div class="flash ok">' . e( t( $m, n => $req->q('n') ) ) . '</div>' if $m =~ /\A[a-z_]+\z/;
    }
    if ( ( my $m = $req->q('err') ) ne '' ) {
        $flash .= '<div class="flash bad">' . e( t('error') ) . ': ' . e($m) . '</div>';
    }

    my $collect = '';
    if ($nav) {
        my $last = MailInsight::Settings::get_int('last_collect');
        $collect = '<small class="muted">' . e( t('last_collect') ) . ': ' . e( $last ? MailInsight::UI::Html::ago($last) : t('never') ) . '</small>';
        my $err = MailInsight::Settings::get('last_collect_error');
        if ( $err ne '' && $acl->root && $err =~ /\A(\d+) (.*)/s && $1 >= $last ) {
            $collect .= ' <span class="tag tag-bad" title="' . e($2) . '">' . e( t('collector_error') ) . '</span>';
        }
    }

    my $css = MailInsight::UI::Html::asset('app.css');
    my $js  = MailInsight::UI::Html::asset('app.js');
    ( my $lang = MailInsight::UI::Lang::code() ) =~ tr/_/-/;

    # Só o conteúdo: o Request coloca dentro do layout do WHM (menu lateral e topo)
    $self->{title} = $title;
    $self->{lang}  = $lang;
    return qq{<style>$css</style><div class="mi wrap" data-locale="} . MailInsight::UI::Html::locale() . '">'
      . '<div class="top"><div class="brand"><div class="logo">@</div><div><h1>' . e( t('app_name') ) . '</h1>'
      . '<small class="muted">' . e( t('app_tagline') ) . '</small></div></div>'
      . qq{<div class="row-actions">$collect <span class="seg">$langs</span></div></div>}
      . $navhtml . $flash . $content
      . '<div class="footer">Mail Insight ' . e($MailInsight::VERSION) . '</div>'
      . qq{</div><script>$js</script>};
}

# Envia a página dentro do layout do WHM
sub send_page {
    my ( $self, $inner ) = @_;
    $self->{req}->send_whm( $self->{title} || t('app_name'), $inner, $self->{lang} || 'pt-BR' );
    return;
}

sub open_alerts_count {
    my ($self) = @_;
    my $scope = $self->{acl}->scope;
    my $dbh   = MailInsight::DB::dbh();
    return ( $dbh->selectrow_array('SELECT COUNT(*) FROM alerts WHERE resolved = 0') )[0] if !$scope;
    return 0 if !@$scope;
    return ( $dbh->selectrow_array( 'SELECT COUNT(*) FROM alerts WHERE resolved = 0 AND cpuser IN (' . join( ',', ('?') x @$scope ) . ')', undef, @$scope ) )[0];
}

sub range_params {
    my ($self) = @_;
    return $self->period eq 'custom' ? ( from => $self->{req}->q('from'), to => $self->{req}->q('to') ) : ();
}

# Filtro de período (botões + intervalo personalizado)
sub period_filter {
    my ( $self, $page, @extra ) = @_;
    my $period = $self->period;
    my $h      = '<div class="filters"><span class="seg">';
    for my $p (@MailInsight::Stats::PERIODS) {
        $h .= '<a href="' . e( url( BASE, page => $page, period => $p, @extra ) ) . '"' . ( $period eq $p ? ' class="on"' : '' ) . '>'
          . e( MailInsight::UI::Html::period_label($p) ) . '</a>';
    }
    $h .= '</span><form method="get" action="' . BASE . '" class="row-actions">';
    my %hidden = ( page => $page, period => 'custom', @extra );
    $h .= '<input type="hidden" name="' . e($_) . '" value="' . e( $hidden{$_} ) . '">' for sort keys %hidden;
    my $from = $self->{req}->q('from') || MailInsight::Util::ymd( time - 29 * 86400 );
    my $to   = $self->{req}->q('to')   || MailInsight::Util::ymd(time);
    $h .= '<input type="date" name="from" value="' . e($from) . '"> – <input type="date" name="to" value="' . e($to) . '">'
      . '<button class="btn' . ( $period eq 'custom' ? ' primary' : '' ) . '">' . e( t('period_custom') ) . '</button></form></div>';
    return $h;
}

sub _card {
    my ( $label, $s, $href, $on ) = @_;
    my $inner = '<div class="k">' . e($label) . '</div><div class="v">' . num( $s->{sent} ) . '</div>'
      . '<div class="s">' . e( t('failed_short') ) . ' ' . num( $s->{failed} ) . ' (' . pct( $s->{failed}, $s->{sent} ) . ')'
      . ' · ' . e( t('deferred_short') ) . ' ' . num( $s->{deferred} ) . '</div>';
    return $href
      ? '<a class="card' . ( $on ? ' on' : '' ) . '" href="' . e($href) . '" style="text-decoration:none;color:inherit">' . $inner . '</a>'
      : '<div class="card on">' . $inner . '</div>';
}

# Cards dos 5 períodos
sub period_cards {
    my ( $self, $cpuser, $page, @extra ) = @_;
    my $period = $self->period;
    my $all    = $self->{stats}->summary_all($cpuser);
    my $h      = '<div class="cards">';
    for my $p (@MailInsight::Stats::PERIODS) {
        $h .= _card( MailInsight::UI::Html::period_label($p), $all->{$p}, url( BASE, page => $page, period => $p, @extra ), $p eq $period );
    }
    $h .= _card( t('period_custom'), $self->{stats}->summary( 'custom', $cpuser ) ) if $period eq 'custom';
    return $h . '</div>';
}

sub _rate_cell {
    my ($r) = @_;
    my $rate = MailInsight::Stats::fail_rate($r);
    my $txt  = num( $rate, 1 ) . '%';
    return qq{<td class="n" data-v="$rate">} . ( $rate >= 20 && $r->{sent} >= 10 ? qq{<span class="tag tag-bad">$txt</span>} : $txt ) . '</td>';
}

# Tabela de uma dimensão
sub dim_table {
    my ( $self, $rows, $first, $label, $extra_col, $extra_head ) = @_;
    return MailInsight::UI::Html::empty( t('no_data_period') ) if !@$rows;
    my $total = 0;
    $total += $_->{sent} for @$rows;
    my $h = '<div class="scroll"><table class="t"><thead><tr><th data-sort>' . e($first) . '</th>'
      . '<th class="n" data-sort>' . e( t('col_sent') ) . '</th><th class="n">%</th>'
      . '<th class="n" data-sort>' . e( t('status_delivered') ) . '</th><th class="n" data-sort>' . e( t('status_failed') ) . '</th>'
      . '<th class="n" data-sort>' . e( t('status_deferred') ) . '</th><th class="n" data-sort>' . e( t('col_fail_rate') ) . '</th>'
      . ( $extra_head ? '<th>' . e($extra_head) . '</th>' : '' ) . '</tr></thead><tbody>';
    for my $r (@$rows) {
        $h .= '<tr><td>' . ( $label ? $label->( $r->{value} ) : e( $r->{value} ) ) . '</td>'
          . qq{<td class="n" data-v="$r->{sent}">} . num( $r->{sent} ) . '</td><td class="n">' . pct( $r->{sent}, $total ) . '</td>'
          . qq{<td class="n" data-v="$r->{delivered}">} . num( $r->{delivered} ) . qq{</td><td class="n" data-v="$r->{failed}">} . num( $r->{failed} ) . '</td>'
          . qq{<td class="n" data-v="$r->{deferred}">} . num( $r->{deferred} ) . '</td>' . _rate_cell($r)
          . ( $extra_col ? '<td>' . $extra_col->( $r->{value} ) . '</td>' : '' ) . '</tr>';
    }
    return $h . '</tbody></table></div>';
}

sub outgoing_tag {
    my ($user) = @_;
    my $st = MailInsight::Actions::outgoing_status($user);
    return '<span class="tag tag-bad">✕ ' . e( t('outgoing_suspended') ) . '</span>' if $st eq 'suspended';
    return '<span class="tag tag-warn">⏸ ' . e( t('outgoing_hold') ) . '</span>'     if $st eq 'hold';
    return '<span class="tag tag-ok">✓ ' . e( t('outgoing_active') ) . '</span>';
}

sub csrf_field { my ($self) = @_; return '<input type="hidden" name="csrf" value="' . e( $self->{acl}->csrf ) . '">' }

# Formulário POST de uma ação
sub action_form {
    my ( $self, $do, $fields, $label, $cls, $confirm ) = @_;
    $cls ||= 'btn sm';
    my $h = '<form class="inline" method="post" action="' . BASE . '?page=action"' . ( $confirm ? ' data-confirm="' . e($confirm) . '"' : '' ) . '>'
      . $self->csrf_field . '<input type="hidden" name="do" value="' . e($do) . '">';
    $h .= '<input type="hidden" name="' . e($_) . '" value="' . e( $fields->{$_} ) . '">' for sort keys %$fields;
    return $h . '<button class="' . e($cls) . '">' . e($label) . '</button></form>';
}

sub account_link {
    my ( $self, $user, $period ) = @_;
    return '<a href="' . e( url( BASE, page => 'account', user => $user, period => $period || $self->period ) ) . '">' . e($user) . '</a>';
}

sub _panel_head {
    my ( $title, $right ) = @_;
    return '<div class="top" style="margin-bottom:8px"><h2 style="margin:0">' . e($title) . '</h2>' . ( $right // '' ) . '</div>';
}

# ====================================================================== páginas

sub page_dashboard {
    my ($self) = @_;
    my $period = $self->period;
    my $st     = $self->{stats};
    my @range  = $self->range_params;

    my $h = $self->period_filter('dashboard') . $self->period_cards( undef, 'dashboard' );
    $h .= '<div class="panel"><h2>' . e( t('chart_volume') ) . ' — ' . e( MailInsight::UI::Html::period_label($period) ) . '</h2>'
      . MailInsight::UI::Html::chart_bars( $st->series($period) ) . '</div>';

    my @prov = map {
        { label => MailInsight::UI::Html::provider( $_->{value}, $self->{labels} ), value => $_->{sent},
          href => url( BASE, page => 'providers', provider => $_->{value}, period => $period, @range ) }
    } @{ $st->by_dim( 'provider', $period, undef, 12 ) };

    my $rows = $st->accounts_table;
    my $key  = $period;
    if ( $period eq 'custom' ) { $_->{p}{custom} = $st->summary( 'custom', $_->{cpuser} ) for @$rows; }
    my @top = map {
        { label => $_->{cpuser}, sub => $_->{main_domain} // '', value => $_->{p}{$key}{sent},
          href => url( BASE, page => 'account', user => $_->{cpuser}, period => $period, @range ) }
    } grep { $_->{p}{$key}{sent} || $_->{p}{$key}{deferred} }
      ( sort { $b->{p}{$key}{sent} <=> $a->{p}{$key}{sent} } @$rows )[ 0 .. ( @$rows > 10 ? 9 : $#$rows ) ];

    $h .= '<div class="grid2"><div class="panel"><h2>' . e( t('by_provider') ) . '</h2>' . MailInsight::UI::Html::chart_hbars( \@prov, 12 ) . '</div>'
      . '<div class="panel"><h2>' . e( t('top_accounts') ) . '</h2>' . MailInsight::UI::Html::chart_hbars( \@top, 10 )
      . '<p><a href="' . e( url( BASE, page => 'accounts', period => $period ) ) . '">' . e( t('see_all_accounts') ) . ' →</a></p></div></div><br>';

    my @src = map { { label => MailInsight::UI::Html::source( $_->{value} ), value => $_->{sent} } } @{ $st->by_dim( 'source', $period ) };
    my $alerts = $self->alerts_list( 1, 6 );
    my $typos  = $self->typo_panel( $st->typo_recipients( undef, 30 ), 1 );
    $h .= '<div class="grid2"><div class="panel"><h2>' . e( t('by_source') ) . '</h2>' . MailInsight::UI::Html::chart_hbars( \@src ) . '</div>'
      . '<div class="panel"><h2>' . e( t('open_alerts') ) . '</h2>' . ( $alerts || MailInsight::UI::Html::empty( t('no_alerts') ) )
      . '<p><a href="' . BASE . '?page=alerts">' . e( t('nav_alerts') ) . ' →</a></p></div></div>';
    $h .= "<br>$typos" if $typos;
    return $h;
}

# Destinatários com domínio provavelmente digitado errado
sub typo_panel {
    my ( $self, $rows, $show_user ) = @_;
    return '' if !@$rows;
    my $blocked = MailInsight::Blocklist::blocked_set();
    my $h = '<div class="panel"><h2>⚠ ' . e( t('typo_title') ) . '</h2><p class="muted"><small>' . e( t('typo_help') ) . '</small></p>'
      . '<div class="scroll"><table class="t"><thead><tr>' . ( $show_user ? '<th data-sort>' . e( t('col_account') ) . '</th>' : '' )
      . '<th data-sort>' . e( t('col_to') ) . '</th><th>' . e( t('col_suggestion') ) . '</th>'
      . '<th class="n" data-sort>' . e( t('col_attempts') ) . '</th><th data-sort>' . e( t('col_last') ) . '</th></tr></thead><tbody>';
    for my $r ( @$rows[ 0 .. ( @$rows > 50 ? 49 : $#$rows ) ] ) {
        $h .= '<tr>' . ( $show_user ? '<td>' . $self->account_link( $r->{cpuser} ) . '</td>' : '' )
          . '<td class="mono">' . e( $r->{recipient} ) . ( $blocked->{ $r->{recipient} } ? ' <span class="tag tag-bad">⛔ ' . e( t('blocked_tag') ) . '</span>' : '' ) . '</td><td class="mono"><strong>' . e( $r->{fixed} ) . '</strong></td>'
          . qq{<td class="n" data-v="$r->{attempts}">} . num( $r->{attempts} ) . '</td>'
          . qq{<td data-v="$r->{last_ts}">} . e( MailInsight::UI::Html::datetime( $r->{last_ts} ) ) . '</td></tr>';
    }
    return $h . '</tbody></table></div></div>';
}

sub page_accounts {
    my ($self) = @_;
    my $req    = $self->{req};
    my $period = $self->period;
    $period = '24h' if $period eq 'custom';
    my $search = $req->q('s');
    my $owner  = $self->{acl}->root ? $req->q('owner') : '';
    my $active = $req->q( 'active', '1' ) eq '1';

    my $rows = $self->{stats}->accounts_table( $search, $owner );
    $rows = [ grep { $_->{p}{total}{sent} + $_->{p}{total}{deferred} > 0 } @$rows ] if $active;
    $rows = [ sort { $b->{p}{$period}{sent} <=> $a->{p}{$period}{sent} || $a->{cpuser} cmp $b->{cpuser} } @$rows ];

    my $h = '<div class="filters"><form method="get" action="' . BASE . '" class="row-actions">'
      . '<input type="hidden" name="page" value="accounts"><input type="hidden" name="period" value="' . e($period) . '">'
      . '<input type="text" name="s" value="' . e($search) . '" placeholder="' . e( t('search_account') ) . '">';
    if ( $self->{acl}->root ) {
        my $owners = MailInsight::DB::dbh()->selectcol_arrayref('SELECT DISTINCT owner FROM accounts ORDER BY owner');
        $h .= '<select name="owner"><option value="">' . e( t('all_owners') ) . '</option>';
        $h .= '<option' . ( $_ eq $owner ? ' selected' : '' ) . '>' . e($_) . '</option>' for @$owners;
        $h .= '</select>';
    }
    $h .= '<input type="hidden" name="active" value="0"><label><input type="checkbox" name="active" value="1"' . ( $active ? ' checked' : '' ) . '> '
      . e( t('only_senders') ) . '</label><button class="btn primary">' . e( t('filter') ) . '</button></form>'
      . '<span class="seg">';
    for my $p (@MailInsight::Stats::PERIODS) {
        $h .= '<a href="' . e( url( BASE, page => 'accounts', period => $p, s => $search, owner => $owner, active => $active ? 1 : 0 ) ) . '"'
          . ( $p eq $period ? ' class="on"' : '' ) . '>' . e( MailInsight::UI::Html::period_label($p) ) . '</a>';
    }
    $h .= '</span><a class="btn" href="' . e( url( BASE, page => 'export', type => 'accounts', s => $search, owner => $owner ) ) . '">⤓ CSV</a></div>';

    $h .= '<div class="panel"><div class="scroll"><table class="t"><thead><tr><th data-sort>' . e( t('col_account') ) . '</th>'
      . ( $self->{acl}->root ? '<th data-sort>' . e( t('col_owner') ) . '</th>' : '' );
    $h .= '<th class="n" data-sort>' . e( MailInsight::UI::Html::period_label($_) ) . '</th>' for @MailInsight::Stats::PERIODS;
    $h .= '<th class="n" data-sort>' . e( t('col_fail_rate') . ' (' . MailInsight::UI::Html::period_label($period) . ')' ) . '</th>'
      . '<th>' . e( t('col_outgoing') ) . '</th></tr></thead><tbody>';
    $h .= '<tr><td colspan="9" class="muted">' . e( t('no_accounts') ) . '</td></tr>' if !@$rows;
    for my $r (@$rows) {
        $h .= '<tr><td data-v="' . e( $r->{cpuser} ) . '">' . $self->account_link( $r->{cpuser}, $period )
          . '<br><small class="muted">' . e( $r->{main_domain} ) . '</small></td>'
          . ( $self->{acl}->root ? '<td>' . e( $r->{owner} ) . '</td>' : '' );
        $h .= qq{<td class="n" data-v="$r->{p}{$_}{sent}">} . num( $r->{p}{$_}{sent} ) . '</td>' for @MailInsight::Stats::PERIODS;
        $h .= _rate_cell( $r->{p}{$period} ) . '<td>' . outgoing_tag( $r->{cpuser} ) . '</td></tr>';
    }
    return $h . '</tbody></table></div><p class="muted"><small>' . e( t('count_note') ) . '</small></p></div>';
}

sub page_account {
    my ($self) = @_;
    my $req  = $self->{req};
    my $user = $req->q('user');
    return $self->denied if !$self->{acl}->can($user);
    my $st     = $self->{stats};
    my $period = $self->period;
    my @range  = $self->range_params;

    my $info   = MailInsight::DB::dbh()->selectrow_hashref( 'SELECT * FROM accounts WHERE cpuser = ?', undef, $user ) || {};
    my $limits = MailInsight::Actions::limits($user);
    my $used   = $st->last_hour_count($user);
    my $status = MailInsight::Actions::outgoing_status($user);

    my $h = '<div class="top"><div><h1 style="font-size:20px">' . e($user) . ' <small class="muted">' . e( $info->{main_domain} ) . '</small></h1>'
      . '<small class="muted">' . e( t('col_owner') ) . ': ' . e( $info->{owner} ) . '</small></div><div class="row-actions">' . outgoing_tag($user);
    if ( $status eq 'active' ) {
        $h .= $self->action_form( 'outgoing', { op => 'hold', user => $user }, t('btn_hold'), 'btn sm', t( 'confirm_hold', user => $user ) )
          . $self->action_form( 'outgoing', { op => 'suspend', user => $user }, t('btn_suspend'), 'btn sm danger', t( 'confirm_suspend', user => $user ) );
    }
    elsif ( $status eq 'hold' ) {
        $h .= $self->action_form( 'outgoing', { op => 'release', user => $user }, t('btn_release'), 'btn sm primary' )
          . $self->action_form( 'outgoing', { op => 'suspend', user => $user }, t('btn_suspend'), 'btn sm danger', t( 'confirm_suspend', user => $user ) );
    }
    else {
        $h .= $self->action_form( 'outgoing', { op => 'unsuspend', user => $user }, t('btn_unsuspend'), 'btn sm primary' );
    }
    $h .= '<a class="btn sm" href="' . e( url( BASE, page => 'queue', user => $user ) ) . '">' . e( t('nav_queue') ) . '</a></div></div>';

    $h .= $self->period_filter( 'account', user => $user ) . $self->period_cards( $user, 'account', user => $user );

    # Limite por hora
    my $eff = $limits->{effective};
    my $pu  = $eff > 0 ? ( $used * 100 / $eff > 100 ? 100 : $used * 100 / $eff ) : 0;
    my $mc  = $pu >= 90 ? ' bad' : $pu >= 70 ? ' warn' : '';
    $h .= '<div class="grid2"><div class="panel"><h2>' . e( t('hourly_limit') ) . '</h2>'
      . '<div>' . e( t( 'last_hour_usage', n => num($used), limit => $eff > 0 ? num($eff) : t('unlimited') ) ) . '</div>'
      . ( $eff > 0 ? sprintf( '<div class="meter%s"><div style="width:%.1f%%"></div></div>', $mc, $pu ) : '' )
      . '<small class="muted">' . e( t( 'limit_source',
            account => $limits->{account} ? num( $limits->{account} ) : t('limit_default'),
            server  => $limits->{server}  ? num( $limits->{server} )  : t('unlimited') ) ) . '</small>'
      . '<form method="post" action="' . BASE . '?page=action" class="row-actions" style="margin-top:10px">' . $self->csrf_field
      . '<input type="hidden" name="do" value="limit"><input type="hidden" name="user" value="' . e($user) . '">'
      . '<input type="number" min="0" name="limit" style="width:120px" value="' . e( $limits->{account} // 0 ) . '">'
      . '<button class="btn sm primary">' . e( t('btn_set_limit') ) . '</button><small class="muted">' . e( t('limit_zero_help') ) . '</small></form></div>';

    my @src = map { { label => MailInsight::UI::Html::source( $_->{value} ), value => $_->{sent} } } @{ $st->by_dim( 'source', $period, $user ) };
    $h .= '<div class="panel"><h2>' . e( t('by_source') ) . '</h2>' . MailInsight::UI::Html::chart_hbars( \@src ) . '</div></div><br>';
    $h .= '<div class="panel"><h2>' . e( t('chart_volume') ) . '</h2>' . MailInsight::UI::Html::chart_bars( $st->series( $period, $user ) ) . '</div>';

    my @exp = ( page => 'export', type => 'dim', user => $user, period => $period, @range );

    $h .= '<div class="panel">' . _panel_head( t('by_provider'), '<a class="btn sm" href="' . e( url( BASE, @exp, dim => 'provider' ) ) . '">⤓ CSV</a>' )
      . $self->dim_table( $st->by_dim( 'provider', $period, $user ), t('col_provider'),
        sub { e( MailInsight::UI::Html::provider( $_[0], $self->{labels} ) ) } ) . '</div>';

    # Caixas, com IPs das últimas 24 h e troca de senha
    my $ips      = $st->mailbox_ips($user);
    my $accounts = MailInsight::Collector::Accounts->new;
    $h .= '<div class="panel">' . _panel_head( t('by_mailbox'), '<a class="btn sm" href="' . e( url( BASE, @exp, dim => 'mailbox' ) ) . '">⤓ CSV</a>' )
      . $self->dim_table(
        $st->by_dim( 'mailbox', $period, $user ), t('col_mailbox'),
        sub {
            my $v = shift;
            my $s = e($v);
            if ( my $i = $ips->{$v} ) {
                $s .= '<br><small class="' . ( $i->{ips} >= 5 ? 'tag tag-bad' : 'muted' ) . '" title="' . e( $i->{list} ) . '">' . e( t( 'ips_24h', n => $i->{ips} ) ) . '</small>';
            }
            return $s;
        },
        sub {
            my $v = shift;
            return '' if $v !~ /\A[^\s@]+@[^\s@]+\z/ || ( $accounts->user_by_address($v) // '' ) ne $user;
            return $self->action_form( 'password', { user => $user, mailbox => $v }, t('btn_reset_password'), 'btn sm', t( 'confirm_password', mailbox => $v ) );
        },
        t('col_actions') ) . '</div>';

    my $scripts = $st->by_dim( 'script', $period, $user );
    if (@$scripts) {
        $h .= '<div class="panel"><h2>' . e( t('by_script') ) . '</h2><p class="muted"><small>' . e( t('script_note') ) . '</small></p>'
          . $self->dim_table( $scripts, t('col_script_dir'), sub { '<span class="mono">' . e( $_[0] ) . '</span>' },
            sub { '<a class="btn sm" href="' . e( url( BASE, page => 'script', user => $user, dir => $_[0] ) ) . '">' . e( t('btn_investigate') ) . '</a>' },
            t('col_actions') ) . '</div>';
    }

    $h .= '<div class="grid2"><div class="panel"><h2>' . e( t('top_domains') ) . '</h2>'
      . $self->dim_table( $st->top_domains( $user, 30, 15 ), t('col_domain') ) . '</div>'
      . '<div class="panel">' . _panel_head( t('dns_auth'), $self->action_form( 'dns_run', { user => $user }, t('btn_check_now') ) )
      . $self->dns_table( MailInsight::Reputation::dns_results( [$user] ), 0 ) . '</div></div><br>';

    $h .= $self->typo_panel( $st->typo_recipients( $user, 30 ), 0 );
    my $blk = MailInsight::Blocklist::list( cpuser => $user );
    if (@$blk) {
        $h .= '<div class="panel"><h2>⛔ ' . e( t('blocked_title') ) . ' <small class="muted">(' . num( scalar @$blk ) . ')</small></h2>'
          . $self->blocked_table( $blk, 0 ) . '</div>';
    }
    if ( my $disc = $st->discarded_count( $user, 86400 ) ) {
        $h .= '<div class="flash bad">⛔ ' . e( t( 'discarded_24h', n => num($disc) ) ) . '</div>';
    }

    my $sf    = $req->q('status');
    my $links = '<span class="seg">';
    for my $it ( [ '' => t('all') ], [ delivered => t('status_delivered') ], [ failed => t('status_failed') ], [ deferred => t('status_deferred') ], [ discarded => t('status_discarded') ], [ refused => t('status_refused') ] ) {
        $links .= '<a href="' . e( url( BASE, page => 'account', user => $user, period => $period, status => $it->[0], @range ) . '#msgs' ) . '"'
          . ( $sf eq $it->[0] ? ' class="on"' : '' ) . '>' . e( $it->[1] ) . '</a>';
    }
    $links .= '</span>';
    $h .= '<div class="panel" id="msgs">' . _panel_head( t('last_messages'), $links )
      . $self->messages_table( $st->last_deliveries( $user, 50, $sf || undef ), 0 ) . '</div>';

    my $log = MailInsight::Util::audit_recent( undef, 20, $user );
    $h .= '<div class="panel"><h2>' . e( t('actions_history') ) . '</h2>' . $self->audit_table($log) . '</div>' if @$log;
    return $h;
}

sub messages_table {
    my ( $self, $rows, $show_user ) = @_;
    return MailInsight::UI::Html::empty( t('no_messages') ) if !@$rows;
    my $h = '<div class="scroll"><table class="t"><thead><tr><th>' . e( t('col_date') ) . '</th>'
      . ( $show_user ? '<th>' . e( t('col_account') ) . '</th>' : '' )
      . '<th>' . e( t('col_from') ) . '</th><th>' . e( t('col_to') ) . '</th><th>' . e( t('col_provider') ) . '</th>'
      . '<th>' . e( t('col_status') ) . '</th><th>' . e( t('col_subject') ) . '</th></tr></thead><tbody>';
    for my $r (@$rows) {
        my $from = $r->{mailbox} // $r->{sender} // '';
        $h .= '<tr><td style="white-space:nowrap">' . e( MailInsight::UI::Html::datetime( $r->{ts} ) ) . '</td>'
          . ( $show_user ? '<td>' . $self->account_link( $r->{cpuser} ) . '</td>' : '' )
          . '<td>' . e($from) . '<br><small class="muted">' . e( MailInsight::UI::Html::source( $r->{source} ) ) . ( $r->{client_ip} ? ' · ' . e( $r->{client_ip} ) : '' ) . '</small></td>'
          . '<td>' . e( $r->{recipient} ) . MailInsight::UI::Html::typo_hint( $r->{recipient}, $r->{status} ) . '</td><td>' . e( MailInsight::UI::Html::provider( $r->{provider}, $self->{labels} ) ) . '</td>'
          . '<td>' . MailInsight::UI::Html::status_tag( $r->{status} ) . ( $r->{error} ? '<br><small class="muted">' . e( substr( $r->{error}, 0, 140 ) ) . '</small>' : '' ) . '</td>'
          . '<td>' . e( substr( $r->{subject} // '', 0, 80 ) ) . '</td></tr>';
    }
    return $h . '</tbody></table></div>';
}

sub audit_table {
    my ( $self, $rows ) = @_;
    my $h = '<div class="scroll"><table class="t"><thead><tr><th>' . e( t('col_date') ) . '</th><th>' . e( t('col_actor') ) . '</th>'
      . '<th>' . e( t('col_account') ) . '</th><th>' . e( t('col_action') ) . '</th><th>' . e( t('col_details') ) . '</th></tr></thead><tbody>';
    for my $r (@$rows) {
        $h .= '<tr><td style="white-space:nowrap">' . e( MailInsight::UI::Html::datetime( $r->{ts} ) ) . '</td><td>' . e( $r->{actor} ) . '</td>'
          . '<td>' . e( $r->{cpuser} ) . '</td><td>' . e( t( 'action_' . $r->{action} ) ) . '</td><td class="mono">' . e( $r->{details} ) . '</td></tr>';
    }
    return $h . '</tbody></table></div>';
}

sub page_script {
    my ($self) = @_;
    my $user = $self->{req}->q('user');
    my $dir  = $self->{req}->q('dir');
    return $self->denied if !$self->{acl}->can($user);
    my $files = MailInsight::Actions::script_candidates( $dir, $user );
    my $h = '<p><a href="' . e( url( BASE, page => 'account', user => $user ) ) . '">← ' . e($user) . '</a></p>'
      . '<div class="panel"><h2>' . e( t('script_investigate') ) . '</h2><p class="mono">' . e($dir) . '</p>'
      . '<p class="muted"><small>' . e( t('script_help') ) . '</small></p>';
    return $h . MailInsight::UI::Html::empty( t('script_none') ) . '</div>' if !@$files;

    $h .= '<div class="scroll"><table class="t"><thead><tr><th data-sort>' . e( t('col_file') ) . '</th><th data-sort>' . e( t('col_modified') ) . '</th>'
      . '<th class="n" data-sort>' . e( t('col_size') ) . '</th><th>' . e( t('col_found') ) . '</th><th>' . e( t('col_actions') ) . '</th></tr></thead><tbody>';
    for my $f (@$files) {
        my $hits = @{ $f->{hits} } ? join( ', ', @{ $f->{hits} } ) : '—';
        my $tag  = $f->{suspicious} ? '<span class="tag tag-bad">' . e($hits) . '</span>'
          : @{ $f->{hits} } ? '<span class="tag tag-warn">' . e($hits) . '</span>' : '<span class="muted">—</span>';
        $h .= '<tr><td class="mono">' . e( $f->{name} ) . ' <small class="muted">' . e( $f->{perms} ) . '</small></td>'
          . qq{<td data-v="$f->{mtime}">} . e( MailInsight::UI::Html::datetime( $f->{mtime} ) ) . qq{</td><td class="n" data-v="$f->{size}">} . num( $f->{size} ) . '</td>'
          . "<td>$tag</td><td>"
          . ( $f->{blocked}
            ? '<span class="tag tag-bad">' . e( t('blocked') ) . '</span> ' . $self->action_form( 'script_unblock', { user => $user, file => $f->{file}, dir => $dir }, t('btn_unblock') )
            : $self->action_form( 'script_block', { user => $user, file => $f->{file}, dir => $dir }, t('btn_block'), 'btn sm danger', t( 'confirm_block', file => $f->{name} ) ) )
          . '</td></tr>';
    }
    return $h . '</tbody></table></div></div>';
}

sub page_providers {
    my ($self) = @_;
    my $st       = $self->{stats};
    my $period   = $self->period;
    my $provider = $self->{req}->q('provider');
    my $h        = $self->period_filter( 'providers', $provider ne '' ? ( provider => $provider ) : () );

    my $rows = $st->by_dim( 'provider', $period, undef, 50 );
    my @bars = map {
        { label => MailInsight::UI::Html::provider( $_->{value}, $self->{labels} ), value => $_->{sent},
          href => url( BASE, page => 'providers', provider => $_->{value}, period => $period, $self->range_params ) }
    } @$rows;
    $h .= '<div class="grid2"><div class="panel"><h2>' . e( t('by_provider') . ' — ' . MailInsight::UI::Html::period_label($period) ) . '</h2>'
      . MailInsight::UI::Html::chart_hbars( \@bars, 15 ) . '</div>';

    if ( $provider ne '' ) {
        $h .= '<div class="panel"><h2>' . e( t( 'accounts_to_provider', provider => MailInsight::UI::Html::provider( $provider, $self->{labels} ) ) ) . '</h2>'
          . $self->dim_table( $st->accounts_for( 'provider', $provider, $period, 30 ), t('col_account'), sub { $self->account_link( $_[0], $period ) } ) . '</div>';
    }
    else {
        $h .= '<div class="panel"><h2>' . e( t('providers_tip_title') ) . '</h2><p class="muted">' . e( t('providers_tip') ) . '</p></div>';
    }
    $h .= '</div><br><div class="panel"><h2>' . e( t('provider_details') ) . '</h2>'
      . $self->dim_table( $rows, t('col_provider'), sub {
            '<a href="' . e( url( BASE, page => 'providers', provider => $_[0], period => $period ) ) . '">' . e( MailInsight::UI::Html::provider( $_[0], $self->{labels} ) ) . '</a>'
        } ) . '</div>';
    if ( $provider ne '' ) {
        $h .= '<div class="panel"><h2>' . e( t('last_failures') ) . '</h2>' . $self->messages_table( $st->last_deliveries( undef, 50, 'failed', $provider ), 1 ) . '</div>';
    }
    return $h;
}

sub page_queue {
    my ($self) = @_;
    my $user = $self->{req}->q('user');
    my $acl  = $self->{acl};
    return $self->denied if ( $user eq '-' && !$acl->root ) || ( $user ne '' && $user ne '-' && !$acl->can($user) );
    my $all = MailInsight::Queue::messages( MailInsight::Collector::Accounts->new, $acl->scope );

    if ( $user eq '' ) {
        my $groups = MailInsight::Queue::group_by_user($all);
        my $h      = '';
        if ( $acl->root ) {
            my $on   = MailInsight::Settings::get_bool('queue_clean_enabled');
            my $last = MailInsight::Settings::get_int('queue_last_clean');
            $h .= '<div class="flash ' . ( $on ? 'ok' : 'info' ) . '">' . e( $on
                  ? t( 'queue_clean_on', hours => MailInsight::Settings::get_int( 'queue_max_age_hours', 48 ), last => $last ? MailInsight::UI::Html::ago($last) : t('never') )
                  : t('queue_clean_off') )
              . ' ' . $self->action_form( 'queue_clean', {}, t('btn_queue_clean'), 'btn sm', t('confirm_queue_clean') ) . '</div>';
        }
        $h .= '<div class="panel"><h2>' . e( t( 'queue_title', n => num( scalar @$all ) ) ) . '</h2>';
        return $h . MailInsight::UI::Html::empty( t('queue_empty') ) . '</div>' if !@$groups;
        $h .= '<div class="scroll"><table class="t"><thead><tr><th data-sort>' . e( t('col_account') ) . '</th><th class="n" data-sort>' . e( t('col_messages') ) . '</th>'
          . '<th class="n" data-sort>' . e( t('col_recipients') ) . '</th><th class="n" data-sort>' . e( t('col_frozen') ) . '</th><th>' . e( t('col_oldest') ) . '</th>'
          . '<th>' . e( t('col_actions') ) . '</th></tr></thead><tbody>';
        for my $g (@$groups) {
            my $label = $g->{cpuser} eq '-' ? t('queue_unidentified') : $g->{cpuser};
            $h .= '<tr><td><a href="' . e( url( BASE, page => 'queue', user => $g->{cpuser} ) ) . '">' . e($label) . '</a></td>'
              . qq{<td class="n" data-v="$g->{count}">} . num( $g->{count} ) . qq{</td><td class="n" data-v="$g->{recipients}">} . num( $g->{recipients} ) . '</td>'
              . qq{<td class="n" data-v="$g->{frozen}">} . num( $g->{frozen} ) . '</td><td>' . e( MailInsight::UI::Html::ago( $g->{oldest} ) ) . '</td><td>'
              . $self->action_form( 'queue_delete', { user => $g->{cpuser}, all => 1 }, t('btn_delete_all'), 'btn sm danger',
                t( 'confirm_queue_all', n => $g->{count}, user => $label ) ) . '</td></tr>';
        }
        return $h . '</tbody></table></div></div>';
    }

    my @msgs  = grep { ( $_->{cpuser} // '-' ) eq $user } @$all;
    my $label = $user eq '-' ? t('queue_unidentified') : $user;
    my $h = '<p><a href="' . BASE . '?page=queue">← ' . e( t('nav_queue') ) . '</a></p>'
      . '<div class="panel"><h2>' . e( t( 'queue_of', user => $label, n => num( scalar @msgs ) ) ) . '</h2>';
    return $h . MailInsight::UI::Html::empty( t('queue_empty') ) . '</div>' if !@msgs;
    $h .= '<form method="post" action="' . BASE . '?page=action" data-confirm="' . e( t('confirm_queue_selected') ) . '">' . $self->csrf_field
      . '<input type="hidden" name="do" value="queue_delete"><input type="hidden" name="user" value="' . e($user) . '">'
      . '<div class="scroll"><table class="t"><thead><tr><th><input type="checkbox" data-checkall="ids"></th><th>ID</th><th>' . e( t('col_date') ) . '</th>'
      . '<th>' . e( t('col_from') ) . '</th><th>' . e( t('col_to') ) . '</th><th>' . e( t('col_subject') ) . '</th></tr></thead><tbody>';
    for my $m ( @msgs[ 0 .. ( @msgs > 500 ? 499 : $#msgs ) ] ) {
        my @rc = @{ $m->{recipients} };
        my $to = join( ', ', @rc[ 0 .. ( @rc > 3 ? 2 : $#rc ) ] ) . ( @rc > 3 ? ' +' . ( @rc - 3 ) : '' );
        $h .= '<tr><td><input type="checkbox" name="ids" value="' . e( $m->{id} ) . '"></td><td class="mono">' . e( $m->{id} )
          . ( $m->{frozen} ? ' <span class="tag tag-warn">' . e( t('frozen') ) . '</span>' : '' ) . '</td>'
          . '<td style="white-space:nowrap">' . e( MailInsight::UI::Html::datetime( $m->{ts} ) ) . '</td>'
          . '<td>' . e( $m->{bounce} ? '<> (bounce)' : $m->{sender} ) . ( $m->{auth} ? '<br><small class="muted">auth: ' . e( $m->{auth} ) . '</small>' : '' ) . '</td>'
          . '<td>' . e($to) . '</td><td>' . e( $m->{subject} ) . '</td></tr>';
    }
    $h .= '</tbody></table></div><p><button class="btn danger">' . e( t('btn_delete_selected') ) . '</button></p></form>';
    $h .= '<p class="muted">' . e( t( 'queue_showing', n => 500, total => scalar @msgs ) ) . '</p>' if @msgs > 500;
    return $h . '</div>';
}

sub blocked_table {
    my ( $self, $rows, $show_user ) = @_;
    return MailInsight::UI::Html::empty( t('blocked_none') ) if !@$rows;
    my $h = '<div class="scroll"><table class="t"><thead><tr>' . ( $show_user ? '<th data-sort>' . e( t('col_account') ) . '</th>' : '' )
      . '<th data-sort>' . e( t('col_to') ) . '</th><th>' . e( t('col_reason') ) . '</th><th class="n" data-sort>' . e( t('col_failures') ) . '</th>'
      . '<th data-sort>' . e( t('col_blocked_at') ) . '</th><th data-sort>' . e( t('col_expires') ) . '</th><th></th></tr></thead><tbody>';
    for my $r (@$rows) {
        my ( $kind, $detail ) = split /:\s*/, ( $r->{reason} // '' ), 2;
        my $label = $kind eq 'typo' ? t('block_reason_typo') : $kind eq 'manual' ? t('block_reason_manual') : t('block_reason_hard');
        $h .= '<tr>' . ( $show_user ? '<td>' . ( $r->{cpuser} ? $self->account_link( $r->{cpuser} ) : '—' ) . '</td>' : '' )
          . '<td class="mono">' . e( $r->{recipient} ) . ( $kind eq 'typo' ? MailInsight::UI::Html::typo_hint( $r->{recipient}, 'failed' ) : '' ) . '</td>'
          . '<td>' . e($label) . ( $detail ? '<br><small class="muted">' . e( substr( $detail, 0, 120 ) ) . '</small>' : '' ) . '</td>'
          . qq{<td class="n" data-v="$r->{failures}">} . num( $r->{failures} ) . '</td>'
          . qq{<td data-v="$r->{blocked_at}">} . e( MailInsight::UI::Html::datetime( $r->{blocked_at} ) ) . '</td>'
          . '<td>' . e( $r->{expires_at} ? MailInsight::UI::Html::datetime( $r->{expires_at} ) : t('block_no_expiry') ) . '</td><td>'
          . $self->action_form( 'unblock', { recipient => $r->{recipient}, back => $show_user ? 'blocked' : 'account', user => $r->{cpuser} // '' },
            t('btn_unblock_rcpt'), 'btn sm', t( 'confirm_unblock', rcpt => $r->{recipient} ) ) . '</td></tr>';
    }
    return $h . '</tbody></table></div>';
}

sub exim_banner {
    my ($self) = @_;
    return '' if !MailInsight::Settings::get_bool('block_enabled');
    my $st = MailInsight::Exim::status();
    return '<div class="flash ok">✓ ' . e( t('exim_active') ) . '</div>' if $st->{active};
    my $h = '<div class="flash bad">✕ ' . e( t('exim_inactive') );
    $h .= ' ' . $self->action_form( 'exim_enable', {}, t('btn_exim_enable'), 'btn sm primary', t('confirm_exim_enable') ) if $self->{acl}->root;
    return $h . '</div>';
}

sub page_blocked {
    my ($self) = @_;
    my $acl  = $self->{acl};
    my $rows = MailInsight::Blocklist::list( scope => $acl->scope );
    my $h = $self->exim_banner
      . '<div class="panel"><h2>' . e( t('blocked_title') ) . ' <small class="muted">(' . num( scalar @$rows ) . ')</small></h2>'
      . '<p class="muted"><small>' . e( t( 'blocked_help', n => MailInsight::Settings::get_int( 'block_threshold', 3 ),
            days => MailInsight::Settings::get_int( 'block_window_days', 7 ) ) ) . '</small></p>'
      . $self->blocked_table( $rows, 1 ) . '</div>';
    if ( $acl->root ) {
        $h .= '<div class="panel"><h2>' . e( t('block_manual_title') ) . '</h2>'
          . '<form method="post" action="' . BASE . '?page=action" class="row-actions">' . $self->csrf_field
          . '<input type="hidden" name="do" value="block_add">'
          . '<input type="email" name="recipient" placeholder="endereco@dominio.com" required style="min-width:260px">'
          . '<input type="text" name="user" placeholder="' . e( t('col_account') ) . ' (' . e( t('optional') ) . ')" style="width:160px">'
          . '<button class="btn sm danger">' . e( t('btn_block_rcpt') ) . '</button></form>'
          . '<p class="muted"><small>' . e( t('block_manual_help') ) . '</small></p></div>';
    }
    return $h;
}

sub alerts_list {
    my ( $self, $only_open, $limit ) = @_;
    my $scope = $self->{acl}->scope;
    my $sql   = 'SELECT * FROM alerts WHERE 1 = 1';
    my @p;
    $sql .= ' AND resolved = 0' if $only_open;
    if ($scope) {
        return '' if !@$scope;
        $sql .= ' AND cpuser IN (' . join( ',', ('?') x @$scope ) . ')';
        push @p, @$scope;
    }
    $sql .= ' ORDER BY ts DESC LIMIT ' . int($limit);
    my $rows = MailInsight::DB::dbh()->selectall_arrayref( $sql, { Slice => {} }, @p );
    return '' if !@$rows;
    my $h = '<div class="scroll"><table class="t"><thead><tr><th>' . e( t('col_date') ) . '</th><th>' . e( t('col_type') ) . '</th>'
      . '<th>' . e( t('col_message') ) . '</th><th></th></tr></thead><tbody>';
    for my $r (@$rows) {
        my $bad = $r->{severity} eq 'critical';
        $h .= '<tr><td style="white-space:nowrap">' . e( MailInsight::UI::Html::datetime( $r->{ts} ) ) . '</td>'
          . '<td><span class="tag tag-' . ( $bad ? 'bad">⚠ ' : 'warn">! ' ) . e( t( 'alert_type_' . MailInsight::Alerts::base_type( $r->{type} ) ) ) . '</span></td>'
          . '<td>' . e( $r->{message} ) . ( $r->{cpuser} ? ' · ' . $self->account_link( $r->{cpuser} ) : '' ) . ( $r->{emailed} ? ' <small class="muted">✉</small>' : '' ) . '</td><td>'
          . ( !$r->{resolved} ? $self->action_form( 'alert_resolve', { id => $r->{id} }, t('btn_resolve') ) : '<span class="tag tag-muted">' . e( t('resolved') ) . '</span>' )
          . '</td></tr>';
    }
    return $h . '</tbody></table></div>';
}

sub page_alerts {
    my ($self) = @_;
    my $open = $self->{req}->q('all') ne '1';
    my $h = '<div class="filters"><span class="seg"><a href="' . BASE . '?page=alerts"' . ( $open ? ' class="on"' : '' ) . '>' . e( t('open_alerts') ) . '</a>'
      . '<a href="' . BASE . '?page=alerts&amp;all=1"' . ( !$open ? ' class="on"' : '' ) . '>' . e( t('all') ) . '</a></span>'
      . $self->action_form( 'alert_resolve', { id => 'all' }, t('btn_resolve_all') )
      . ( $self->{acl}->root ? '<small class="muted">' . e( t( 'alerts_sent_to', email => MailInsight::Alerts::recipient() ) ) . '</small>' : '' ) . '</div>';
    my $list = $self->alerts_list( $open, 300 );
    $h .= '<div class="panel">' . ( $list || MailInsight::UI::Html::empty( t('no_alerts') ) ) . '</div>';
    my $log = MailInsight::Util::audit_recent( $self->{acl}->scope, 50 );
    $h .= '<div class="panel"><h2>' . e( t('actions_history') ) . '</h2>' . ( @$log ? $self->audit_table($log) : MailInsight::UI::Html::empty( t('no_actions') ) ) . '</div>';
    return $h;
}

sub dns_table {
    my ( $self, $rows, $show_user ) = @_;
    return MailInsight::UI::Html::empty( t('dns_not_checked') ) if !@$rows;
    my $tag = sub {
        my ( $v, $kind ) = @_;
        $v //= 'error';
        my $good = $kind eq 'dmarc' ? ( $v eq 'quarantine' || $v eq 'reject' ) : $v eq 'ok';
        my $warn = $kind eq 'dmarc' && $v eq 'none';
        my ( $cls, $icon ) = $good ? ( 'ok', '✓' ) : $v eq 'error' ? ( 'muted', '?' ) : $warn ? ( 'warn', '!' ) : ( 'bad', '✕' );
        return qq{<span class="tag tag-$cls">$icon } . e( t("dns_${kind}_$v") ) . '</span>';
    };
    my $h = '<div class="scroll"><table class="t"><thead><tr><th data-sort>' . e( t('col_domain') ) . '</th>'
      . ( $show_user ? '<th data-sort>' . e( t('col_account') ) . '</th>' : '' )
      . '<th>SPF</th><th>DKIM</th><th>DMARC</th><th>' . e( t('col_checked') ) . '</th></tr></thead><tbody>';
    for my $r (@$rows) {
        $h .= '<tr><td>' . e( $r->{domain} ) . '</td>' . ( $show_user ? '<td>' . $self->account_link( $r->{cpuser} ) . '</td>' : '' )
          . '<td title="' . e( $r->{spf_record} ) . '">' . $tag->( $r->{spf}, 'spf' ) . '</td><td>' . $tag->( $r->{dkim}, 'dkim' ) . '</td>'
          . '<td title="' . e( $r->{dmarc_record} ) . '">' . $tag->( $r->{dmarc}, 'dmarc' ) . '</td>'
          . '<td><small class="muted">' . e( MailInsight::UI::Html::ago( $r->{checked_at} ) ) . '</small></td></tr>';
    }
    return $h . '</tbody></table></div>';
}

sub page_reputation {
    my ($self) = @_;
    my @ips     = MailInsight::Reputation::outbound_ips();
    my $results = MailInsight::Reputation::rbl_results();
    my $last    = MailInsight::Settings::get_int('rbl_last_check');
    my $h = '<div class="panel"><div class="top" style="margin-bottom:8px"><div><h2 style="margin:0">' . e( t('rbl_title') ) . '</h2>'
      . '<small class="muted">' . e( t( 'rbl_ips', ips => @ips ? join( ', ', @ips ) : '—' ) ) . ' · ' . e( t('last_check') ) . ': '
      . e( $last ? MailInsight::UI::Html::ago($last) : t('never') ) . '</small></div>'
      . $self->action_form( 'rbl_run', {}, t('btn_check_now'), 'btn sm primary' ) . '</div>';
    if ( !@$results ) { $h .= MailInsight::UI::Html::empty( t('rbl_not_checked') ); }
    else {
        $h .= '<div class="scroll"><table class="t"><thead><tr><th data-sort>IP</th><th data-sort>' . e( t('col_list') ) . '</th><th>' . e( t('col_status') ) . '</th>'
          . '<th>' . e( t('col_details') ) . '</th><th>' . e( t('col_checked') ) . '</th></tr></thead><tbody>';
        for my $r (@$results) {
            my $s = $r->{listed} == 1 ? '<span class="tag tag-bad">✕ ' . e( t('rbl_listed') ) . '</span>'
              : $r->{listed} == -1 ? '<span class="tag tag-muted">? ' . e( t('rbl_refused') ) . '</span>'
              : '<span class="tag tag-ok">✓ ' . e( t('rbl_clean') ) . '</span>';
            $h .= '<tr><td class="mono">' . e( $r->{ip} ) . '</td><td>' . e( $r->{zone} ) . "</td><td>$s</td>"
              . '<td class="mono">' . e( $r->{answer} ) . '</td><td><small class="muted">' . e( MailInsight::UI::Html::ago( $r->{checked_at} ) ) . '</small></td></tr>';
        }
        $h .= '</tbody></table></div><p class="muted"><small>' . e( t('rbl_refused_help') ) . '</small></p>';
    }
    $h .= '</div>';

    my $probs   = $self->{req}->q( 'problems', '1' ) eq '1';
    my $dnslast = MailInsight::Settings::get_int('dns_auth_last_check');
    $h .= '<div class="panel"><div class="top" style="margin-bottom:8px"><div><h2 style="margin:0">' . e( t('dns_auth') ) . '</h2>'
      . '<small class="muted">' . e( t('last_check') ) . ': ' . e( $dnslast ? MailInsight::UI::Html::ago($dnslast) : t('never') ) . '</small></div>'
      . '<div class="row-actions"><span class="seg"><a href="' . BASE . '?page=reputation&amp;problems=1"' . ( $probs ? ' class="on"' : '' ) . '>' . e( t('only_problems') ) . '</a>'
      . '<a href="' . BASE . '?page=reputation&amp;problems=0"' . ( !$probs ? ' class="on"' : '' ) . '>' . e( t('all') ) . '</a></span>'
      . $self->action_form( 'dns_run', {}, t('btn_check_batch'), 'btn sm primary' ) . '</div></div>'
      . $self->dns_table( MailInsight::Reputation::dns_results( undef, $probs ), 1 ) . '</div>';
    return $h;
}

sub page_settings {
    my ($self) = @_;
    my $s = MailInsight::Settings::all();
    my $field = sub {
        my ( $key, $type, $extra ) = @_;
        $type ||= 'number';
        my $help = MailInsight::UI::Lang::has("set_${key}_help") ? '<div class="help">' . e( t("set_${key}_help") ) . '</div>' : '';
        if ( $type eq 'bool' ) {
            return qq{<div class="field"><label><input type="hidden" name="s[$key]" value="0"><input type="checkbox" name="s[$key]" value="1"}
              . ( ( $s->{$key} // '0' ) eq '1' ? ' checked' : '' ) . '> ' . e( t("set_$key") ) . "</label>$help</div>";
        }
        return '<div class="field"><label>' . e( t("set_$key") ) . qq{</label><input type="$type" name="s[$key]" value="} . e( $s->{$key} ) . '" ' . ( $extra // '' ) . ">$help</div>";
    };

    my $langs = join '', map {
        '<option value="' . $_ . '"' . ( ( $s->{language} // 'pt_BR' ) eq $_ ? ' selected' : '' ) . '>' . e( $MailInsight::UI::Lang::LANGS{$_} ) . '</option>'
    } @MailInsight::UI::Lang::ORDER;

    my $h = '<form method="post" action="' . BASE . '?page=action">' . $self->csrf_field . '<input type="hidden" name="do" value="settings_save">';
    $h .= '<div class="panel"><h2>' . e( t('settings_general') ) . '</h2><div class="settings-grid">'
      . '<div class="field"><label>' . e( t('set_language') ) . '</label><select name="s[language]">' . $langs . '</select><div class="help">' . e( t('set_language_help') ) . '</div></div>'
      . $field->( 'retention_events', 'number', 'min="7" max="365"' ) . $field->( 'retention_hourly', 'number', 'min="2" max="90"' )
      . $field->( 'retention_daily', 'number', 'min="60" max="3650"' ) . $field->( 'collect_interval', 'number', 'min="30" max="3600"' )
      . $field->( 'daily_hour', 'number', 'min="0" max="23"' ) . $field->( 'count_forwards', 'bool' ) . '</div></div>';
    $h .= '<div class="panel"><h2>' . e( t('settings_alerts') ) . '</h2><div class="settings-grid">'
      . $field->( 'alerts_enabled', 'bool' ) . $field->( 'alert_limit_blocked', 'bool' ) . $field->( 'alert_typo_domain', 'bool' )
      . $field->( 'alert_email', 'email', 'placeholder="' . e( MailInsight::Alerts::recipient() ) . '"' )
      . join( '', map { $field->($_) } qw(alert_hourly_limit alert_daily_limit alert_spike_factor alert_spike_min alert_fail_rate alert_fail_min alert_multi_ip alert_new_script_min alert_cooldown) )
      . '</div></div>';
    $h .= '<div class="panel"><h2>' . e( t('settings_block') ) . '</h2><div class="settings-grid">'
      . $field->( 'block_enabled', 'bool' ) . $field->( 'block_typo_immediate', 'bool' ) . $field->( 'alert_recipient_blocked', 'bool' )
      . $field->( 'block_threshold', 'number', 'min="1" max="100"' ) . $field->( 'block_window_days', 'number', 'min="1" max="90"' )
      . $field->( 'block_days', 'number', 'min="0" max="3650"' ) . '</div>' . $self->exim_banner . '</div>';
    $h .= '<div class="panel"><h2>' . e( t('settings_queue') ) . '</h2><div class="settings-grid">'
      . $field->( 'queue_clean_enabled', 'bool' ) . $field->( 'queue_clean_blocked', 'bool' ) . $field->( 'queue_clean_frozen_bounces', 'bool' )
      . $field->( 'queue_max_age_hours', 'number', 'min="0" max="720"' ) . '</div></div>';
    $h .= '<div class="panel"><h2>' . e( t('settings_auto_suspend') ) . '</h2><div class="settings-grid">'
      . $field->( 'auto_suspend', 'bool' ) . $field->('auto_suspend_hourly') . $field->( 'auto_suspend_whitelist', 'text' ) . '</div></div>';
    $h .= '<div class="panel"><h2>' . e( t('settings_cpanel') ) . '</h2><div class="settings-grid">'
      . join( '', map { $field->( $_, 'bool' ) } qw(cpanel_enabled cpanel_show_scripts cpanel_show_messages cpanel_mask_rcpt) )
      . '</div><p class="muted"><small>' . e( t('settings_cpanel_feature') ) . '</small></p></div>';
    $h .= '<div class="panel"><h2>' . e( t('settings_reputation') ) . '</h2><div class="settings-grid">'
      . $field->( 'rbl_enabled', 'bool' ) . $field->( 'dns_auth_enabled', 'bool' ) . $field->('dns_auth_per_run') . $field->( 'dkim_selector', 'text' )
      . '</div><div class="field" style="margin-top:12px"><label>' . e( t('set_rbl_zones') ) . '</label>'
      . '<textarea name="s[rbl_zones]" rows="2">' . e( $s->{rbl_zones} ) . '</textarea><div class="help">' . e( t('set_rbl_zones_help') ) . '</div></div></div>';
    $h .= '<p><button class="btn primary">' . e( t('btn_save') ) . '</button></p></form>';

    my $rules = MailInsight::DB::dbh()->selectall_arrayref( 'SELECT * FROM provider_rules ORDER BY match_type DESC, priority, id', { Slice => {} } );
    $h .= '<div class="panel"><h2>' . e( t('provider_rules') ) . '</h2><p class="muted"><small>' . e( t('provider_rules_help') ) . '</small></p>'
      . '<form method="post" action="' . BASE . '?page=action" class="row-actions" style="margin-bottom:12px">' . $self->csrf_field
      . '<input type="hidden" name="do" value="rule_add">'
      . '<input type="text" name="provider" placeholder="' . e( t('rule_key') ) . '" required pattern="[a-z0-9_-]+" style="width:120px">'
      . '<input type="text" name="label" placeholder="' . e( t('rule_label') ) . '" required>'
      . '<select name="match_type"><option value="mx">MX</option><option value="domain">' . e( t('rule_domain') ) . '</option></select>'
      . '<input type="text" name="pattern" placeholder=".exemplo.com" required>'
      . '<button class="btn primary sm">' . e( t('btn_add') ) . '</button></form>'
      . '<div class="scroll"><table class="t"><thead><tr><th data-sort>' . e( t('rule_key') ) . '</th><th data-sort>' . e( t('rule_label') ) . '</th><th data-sort>' . e( t('col_type') ) . '</th>'
      . '<th data-sort>' . e( t('rule_pattern') ) . '</th><th>' . e( t('col_status') ) . '</th><th></th></tr></thead><tbody>';
    for my $r (@$rules) {
        $h .= '<tr><td class="mono">' . e( $r->{provider} ) . '</td><td>' . e( $r->{label} ) . '</td><td>' . ( $r->{match_type} eq 'mx' ? 'MX' : e( t('rule_domain') ) ) . '</td>'
          . '<td class="mono">' . e( $r->{pattern} ) . '</td><td>'
          . ( $r->{enabled} ? '<span class="tag tag-ok">' . e( t('enabled') ) . '</span>' : '<span class="tag tag-muted">' . e( t('disabled') ) . '</span>' ) . '</td>'
          . '<td class="row-actions">' . $self->action_form( 'rule_toggle', { id => $r->{id} }, $r->{enabled} ? t('btn_disable') : t('btn_enable') )
          . $self->action_form( 'rule_delete', { id => $r->{id} }, t('btn_delete'), 'btn sm danger', t('confirm_delete') ) . '</td></tr>';
    }
    return $h . '</tbody></table></div><p class="muted"><small>' . e( t('provider_rules_note') ) . '</small></p></div>';
}

# ====================================================================== ações

sub handle_action {
    my ($self) = @_;
    my $req   = $self->{req};
    my $acl   = $self->{acl};
    my $go    = sub { $req->redirect( url( BASE, @_ ) ) };
    my $deny  = sub { $go->( page => $_[0] || 'dashboard', err => t('access_denied') ) };

    return $go->( page => 'dashboard', err => t('invalid_token') ) if !$acl->check_csrf( $req->p('csrf') );

    my $do    = $req->p('do');
    my $user  = $req->p('user');
    my $actor = $acl->user;
    return $deny->('accounts') if ( grep { $_ eq $do } qw(outgoing limit script_block script_unblock password) ) && !$acl->can($user);
    return $deny->() if ( grep { $_ eq $do } qw(rbl_run settings_save rule_add rule_delete rule_toggle block_add queue_clean exim_enable) ) && !$acl->root;

    my $result = sub {
        my ( $r, $okkey, @params ) = @_;
        return $go->( @params, ok => $okkey ) if $r->{ok};
        return $go->( @params, err => $r->{error} || t('error') );
    };

    if ( $do eq 'outgoing' ) {
        my $op = $req->p('op');
        return $result->( MailInsight::Actions::outgoing( $op, $user, $actor ), "done_outgoing_$op", page => 'account', user => $user );
    }
    if ( $do eq 'limit' ) {
        my $l = $req->p('limit');
        $l = 0 if $l !~ /\A\d+\z/;
        return $result->( MailInsight::Actions::set_limit( $user, $l, $actor ), 'done_limit', page => 'account', user => $user );
    }
    if ( $do eq 'queue_delete' ) {
        return $deny->('queue') if ( $user eq '-' && !$acl->root ) || ( $user ne '-' && !$acl->can($user) );
        my @valid = map { $_->{id} } grep { ( $_->{cpuser} // '-' ) eq $user }
          @{ MailInsight::Queue::messages( MailInsight::Collector::Accounts->new, $acl->scope ) };
        my %ok  = map { $_ => 1 } @valid;
        my @ids = $req->p('all') eq '1' ? @valid : grep { $ok{$_} } $req->p_all('ids');
        my $r   = MailInsight::Queue::remove( \@ids, $actor, $user eq '-' ? undef : $user );
        return $r->{ok} ? $go->( page => 'queue', ok => 'done_queue', n => $r->{removed} ) : $go->( page => 'queue', err => $r->{error} || t('queue_nothing') );
    }
    if ( $do eq 'script_block' || $do eq 'script_unblock' ) {
        my $r = $do eq 'script_block'
          ? MailInsight::Actions::block_script( $req->p('file'), $user, $actor )
          : MailInsight::Actions::unblock_script( $req->p('file'), $user, $actor );
        return $result->( $r, "done_$do", page => 'script', user => $user, dir => $req->p('dir') );
    }
    if ( $do eq 'password' ) {
        my $mailbox = $req->p('mailbox');
        my $r = MailInsight::Actions::reset_password( $mailbox, $user, MailInsight::Collector::Accounts->new, $actor );
        return $result->( $r, '', page => 'account', user => $user ) if !$r->{ok};
        # mostra a nova senha uma única vez (sem redirecionar)
        $self->{page} = 'account';
        my $html = '<div class="panel"><h2>' . e( t( 'password_changed', mailbox => $mailbox ) ) . '</h2><p>' . e( t('password_once') ) . '</p>'
          . '<p><span class="pw mono">' . e( $r->{password} ) . '</span></p><p><a class="btn primary" href="' . e( url( BASE, page => 'account', user => $user ) ) . '">'
          . e( t('btn_back') ) . '</a></p></div>';
        return $self->send_page( $self->layout( t('app_name'), $html ) );
    }
    if ( $do eq 'unblock' ) {
        my $rcpt = $req->p('recipient');
        my $r    = MailInsight::Blocklist::unblock( $rcpt, $actor, $acl->scope );
        my @back = $req->p('back') eq 'account' && $user ne '' ? ( page => 'account', user => $user ) : ( page => 'blocked' );
        return $result->( $r, 'done_unblock', @back );
    }
    if ( $do eq 'block_add' ) {
        my $u = $user ne '' && $acl->can($user) ? $user : undef;
        return $result->( MailInsight::Blocklist::block( $req->p('recipient'), $u, $actor, $actor ), 'done_block', page => 'blocked' );
    }
    if ( $do eq 'queue_clean' ) {
        require MailInsight::Queue;
        my $c = MailInsight::Queue::autoclean();
        my $n = 0;
        $n += $_ for values %$c;
        MailInsight::Settings::set( 'queue_last_clean', time );
        return $go->( page => 'queue', ok => 'done_queue_clean', n => $n );
    }
    if ( $do eq 'exim_enable' ) {
        my $r = MailInsight::Exim::enable();
        return $result->( $r, 'done_exim_enable', page => 'blocked' );
    }
    if ( $do eq 'alert_resolve' ) {
        my $id    = $req->p('id');
        my $scope = $acl->scope;
        my ( $ssql, @sp ) = ('');
        if ($scope) {
            $ssql = @$scope ? ' AND cpuser IN (' . join( ',', ('?') x @$scope ) . ')' : ' AND 1 = 0';
            @sp   = @$scope;
        }
        my $dbh = MailInsight::DB::dbh();
        if ( $id eq 'all' ) { $dbh->do( "UPDATE alerts SET resolved = 1 WHERE resolved = 0$ssql", undef, @sp ); }
        else                { $dbh->do( "UPDATE alerts SET resolved = 1 WHERE id = ?$ssql", undef, int( $id || 0 ), @sp ); }
        return $go->( page => 'alerts', ok => 'done_resolved' );
    }
    if ( $do eq 'rbl_run' ) {
        MailInsight::Reputation::run_rbl();
        return $go->( page => 'reputation', ok => 'done_rbl' );
    }
    if ( $do eq 'dns_run' ) {
        if ( $user ne '' ) {
            return $deny->('accounts') if !$acl->can($user);
            return $go->( page => 'account', user => $user, ok => 'done_dns', n => MailInsight::Reputation::run_dns_user($user) );
        }
        return $deny->() if !$acl->root;
        return $go->( page => 'reputation', ok => 'done_dns', n => MailInsight::Reputation::run_dns_batch(100) );
    }
    if ( $do eq 'settings_save' ) {
        $self->save_settings;
        return $go->( page => 'settings', ok => 'done_settings' );
    }
    if ( $do eq 'rule_add' ) {
        ( my $prov    = lc $req->p('provider') ) =~ s/[^a-z0-9_-]//g;
        ( my $pattern = lc $req->p('pattern') )  =~ s/[^a-z0-9.\-]//g;
        my $label = substr( $req->p('label'), 0, 60 );
        my $type  = $req->p('match_type') eq 'domain' ? 'domain' : 'mx';
        return $go->( page => 'settings', err => t('invalid_rule') ) if $prov eq '' || $label eq '' || $pattern eq '' || $prov eq 'local' || $prov eq 'outros';
        MailInsight::DB::dbh()->do( 'INSERT INTO provider_rules (provider, label, match_type, pattern, priority) VALUES (?, ?, ?, ?, ?)',
            undef, $prov, $label, $type, $pattern, $type eq 'mx' ? 500 : 1500 );
        MailInsight::Util::audit( $actor, undef, 'rule_add', "$prov $type $pattern" );
        return $go->( page => 'settings', ok => 'done_rule' );
    }
    if ( $do eq 'rule_delete' ) {
        MailInsight::DB::dbh()->do( 'DELETE FROM provider_rules WHERE id = ?', undef, int( $req->p('id') || 0 ) );
        MailInsight::Util::audit( $actor, undef, 'rule_delete', $req->p('id') );
        return $go->( page => 'settings', ok => 'done_rule' );
    }
    if ( $do eq 'rule_toggle' ) {
        MailInsight::DB::dbh()->do( 'UPDATE provider_rules SET enabled = 1 - enabled WHERE id = ?', undef, int( $req->p('id') || 0 ) );
        return $go->( page => 'settings', ok => 'done_rule' );
    }
    return $go->( page => 'dashboard', err => 'ação desconhecida' );
}

sub save_settings {
    my ($self) = @_;
    my $in = $self->{req}->p_group('s');
    my %ints = (
        retention_events => [ 7, 365 ], retention_hourly => [ 2, 90 ], retention_daily => [ 60, 3650 ],
        collect_interval => [ 30, 3600 ], daily_hour => [ 0, 23 ],
        alert_hourly_limit => [ 0, 1e6 ], alert_daily_limit => [ 0, 1e7 ], alert_spike_factor => [ 2, 1000 ],
        alert_spike_min => [ 1, 1e6 ], alert_fail_rate => [ 0, 100 ], alert_fail_min => [ 1, 1e6 ],
        alert_multi_ip => [ 0, 1000 ], alert_new_script_min => [ 0, 1e6 ], alert_cooldown => [ 5, 10080 ],
        auto_suspend_hourly => [ 0, 1e7 ], dns_auth_per_run => [ 1, 5000 ],
        block_threshold => [ 1, 100 ], block_window_days => [ 1, 90 ], block_days => [ 0, 3650 ], queue_max_age_hours => [ 0, 720 ],
    );
    for my $k ( keys %ints ) {
        next if !defined $in->{$k} || $in->{$k} !~ /\A\d+\z/;
        my ( $min, $max ) = @{ $ints{$k} };
        my $v = $in->{$k};
        $v = $min if $v < $min;
        $v = $max if $v > $max;
        MailInsight::Settings::set( $k, int $v );
    }
    for my $k (qw(block_enabled block_typo_immediate alert_recipient_blocked queue_clean_enabled queue_clean_blocked queue_clean_frozen_bounces
        count_forwards alerts_enabled alert_limit_blocked alert_typo_domain auto_suspend cpanel_enabled cpanel_show_scripts cpanel_show_messages cpanel_mask_rcpt rbl_enabled dns_auth_enabled)) {
        MailInsight::Settings::set( $k, $in->{$k} eq '1' ? 1 : 0 ) if defined $in->{$k};
    }
    MailInsight::Settings::set( 'language', $in->{language} ) if defined $in->{language} && $MailInsight::UI::Lang::LANGS{ $in->{language} };
    if ( defined( my $em = $in->{alert_email} ) ) {
        $em =~ s/^\s+|\s+$//g;
        MailInsight::Settings::set( 'alert_email', $em ) if $em eq '' || $em =~ /\A[^\s@]+@[^\s@]+\.[^\s@]+\z/;
    }
    if ( defined( my $wl = $in->{auto_suspend_whitelist} ) ) {
        MailInsight::Settings::set( 'auto_suspend_whitelist', join ',', grep { $_ ne '' } map { s/[^a-z0-9_.-]//gir } split /,/, $wl );
    }
    if ( defined( my $sel = $in->{dkim_selector} ) ) {
        $sel =~ s/[^a-z0-9_.-]//gi;
        MailInsight::Settings::set( 'dkim_selector', $sel || 'default' );
    }
    if ( defined( my $z = $in->{rbl_zones} ) ) {
        my %seen;
        MailInsight::Settings::set( 'rbl_zones', join ',', grep { $_ ne '' && !$seen{$_}++ } map { lc s/[^a-z0-9.\-]//gir } split /[\s,]+/, $z );
    }
    MailInsight::Util::audit( $self->{acl}->user, undef, 'settings_save', '' );
    return;
}

# ====================================================================== CSV

sub _csv_line {
    return join( ';', map { my $v = $_ // ''; $v =~ /[;"\n]/ ? '"' . ( $v =~ s/"/""/gr ) . '"' : $v } @_ ) . "\r\n";
}

sub export {
    my ($self) = @_;
    my $req    = $self->{req};
    my $type   = $req->q('type');
    my $period = $self->period;
    my $st     = $self->{stats};
    my $csv    = "\x{FEFF}";    # BOM para o Excel abrir com acentos
    my $name   = 'mail-insight';

    if ( $type eq 'accounts' ) {
        my $rows = $st->accounts_table( $req->q('s'), $self->{acl}->root ? $req->q('owner') : '' );
        $csv .= _csv_line( t('col_account'), t('col_owner'), t('col_domain'), ( map { MailInsight::UI::Html::period_label($_) } @MailInsight::Stats::PERIODS ),
            t('status_failed') . ' (' . MailInsight::UI::Html::period_label('30d') . ')', t('col_outgoing') );
        for my $r ( sort { $a->{cpuser} cmp $b->{cpuser} } @$rows ) {
            $csv .= _csv_line( $r->{cpuser}, $r->{owner}, $r->{main_domain}, ( map { $r->{p}{$_}{sent} } @MailInsight::Stats::PERIODS ),
                $r->{p}{'30d'}{failed}, MailInsight::Actions::outgoing_status( $r->{cpuser} ) );
        }
        $name .= '-contas';
    }
    elsif ( $type eq 'dim' ) {
        my $user = $req->q('user');
        my $dim  = $req->q('dim');
        return $req->send( $self->denied ) if !$self->{acl}->can($user) || !grep { $_ eq $dim } @MailInsight::Stats::DIMS;
        $csv .= _csv_line( t("col_$dim"), t('col_sent'), t('status_delivered'), t('status_failed'), t('status_deferred') );
        for my $r ( @{ $st->by_dim( $dim, $period, $user, 10000 ) } ) {
            $csv .= _csv_line( $dim eq 'provider' ? MailInsight::UI::Html::provider( $r->{value}, $self->{labels} ) : $r->{value},
                @$r{qw(sent delivered failed deferred)} );
        }
        $name .= "-$user-$dim-$period";
    }
    $name =~ s/[^A-Za-z0-9_.-]/_/g;
    $req->header(qq{Content-Disposition: attachment; filename="$name.csv"});
    $req->send( $csv, 'text/csv; charset=utf-8' );
    return;
}

1;
