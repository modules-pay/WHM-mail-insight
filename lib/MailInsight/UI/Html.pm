package MailInsight::UI::Html;

# Mail Insight - funções de formatação e componentes HTML (WHM e cPanel)
# Os gráficos são desenhados no navegador pelo app.js a partir de JSON embutido.

use strict;
use utf8;
use warnings;

use POSIX ();
use MailInsight ();
use MailInsight::Util ();
use MailInsight::UI::Lang ();

use Exporter 'import';
our @EXPORT_OK = qw(e t num pct url);

sub t { return MailInsight::UI::Lang::t(@_) }

sub e {
    my ($s) = @_;
    $s = '' if !defined $s;
    $s =~ s/&/&amp;/g;
    $s =~ s/</&lt;/g;
    $s =~ s/>/&gt;/g;
    $s =~ s/"/&quot;/g;
    $s =~ s/'/&#39;/g;
    return $s;
}

sub _sep { return MailInsight::UI::Lang::code() eq 'en' ? ( '.', ',' ) : ( ',', '.' ) }

sub num {
    my ( $n, $dec ) = @_;
    $n   ||= 0;
    $dec ||= 0;
    my ( $dp, $th ) = _sep();
    my $s = sprintf( "%.${dec}f", $n );
    my ( $int, $frac ) = split /\./, $s;
    my $neg = $int =~ s/\A-//;
    1 while $int =~ s/(\d)(\d{3})(?!\d)/$1$th$2/;
    return ( $neg ? '-' : '' ) . $int . ( defined $frac ? $dp . $frac : '' );
}

sub pct {
    my ( $part, $total, $dec ) = @_;
    return '0%' if !$total;
    return num( $part * 100 / $total, defined $dec ? $dec : 1 ) . '%';
}

sub locale {
    my %m = ( pt_BR => 'pt-BR', en => 'en-US', es => 'es-ES' );
    return $m{ MailInsight::UI::Lang::code() } || 'pt-BR';
}

sub datetime {
    my ($ts) = @_;
    return '—' if !$ts;
    return POSIX::strftime( MailInsight::UI::Lang::code() eq 'en' ? '%Y-%m-%d %H:%M' : '%d/%m/%Y %H:%M', localtime $ts );
}

sub ago {
    my ($ts) = @_;
    return '—' if !$ts;
    my $d = time - $ts;
    $d = 0 if $d < 0;
    return t( 'ago_seconds', n => $d )                 if $d < 60;
    return t( 'ago_minutes', n => int( $d / 60 ) )     if $d < 3600;
    return t( 'ago_hours',   n => int( $d / 3600 ) )   if $d < 86400;
    return t( 'ago_days',    n => int( $d / 86400 ) );
}

sub period_label { return t( 'period_' . $_[0] ) }

sub provider {
    my ( $key, $labels ) = @_;
    return t('provider_local') if $key eq 'local';
    return t('provider_other') if $key eq 'outros';
    return ( $labels && $labels->{$key} ) || ucfirst $key;
}

sub source { return t( 'source_' . ( $_[0] // 'other' ) ) }

sub status_tag {
    my ($s) = @_;
    my %cls  = ( delivered => 'ok', deferred => 'warn', failed => 'bad', discarded => 'bad', refused => 'bad' );
    my %icon = ( delivered => '✓', deferred => '⏱', failed => '✕', discarded => '⛔', refused => '⛔' );
    return '<span class="tag tag-' . ( $cls{$s} || 'muted' ) . '">' . ( $icon{$s} || '•' ) . ' ' . e( t("status_$s") ) . '</span>';
}

# Sugestão para destinatário com domínio digitado errado (só em falhas)
sub typo_hint {
    my ( $rcpt, $status ) = @_;
    return '' if !defined $rcpt || ( $status // '' ) ne 'failed' || $rcpt !~ /\@([^@]+)\z/;
    require MailInsight::Typo;
    my $sug = MailInsight::Typo::suggest($1) or return '';
    ( my $fixed = $rcpt ) =~ s/\@[^@]+\z/\@$sug/;
    return '<br><span class="tag tag-warn" title="' . e( t('typo_help') ) . '">' . e( t( 'typo_suggest', fixed => $fixed ) ) . '</span>';
}

sub mask {
    my ($addr) = @_;
    my $at = rindex( $addr, '@' );
    return $addr if $at < 0;
    my $local = substr( $addr, 0, $at );
    my $keep  = length($local) > 2 ? 2 : 1;
    return substr( $local, 0, $keep ) . '***' . substr( $addr, $at );
}

sub uri_escape {
    my ($s) = @_;
    $s = '' if !defined $s;
    utf8::encode($s) if utf8::is_utf8($s);
    $s =~ s/([^A-Za-z0-9\-_.~])/sprintf('%%%02X', ord $1)/ge;
    return $s;
}

# url('index.cgi', page => 'x', user => 'y') — ignora valores vazios
sub url {
    my ( $base, @pairs ) = @_;
    my @q;
    while (@pairs) {
        my ( $k, $v ) = splice( @pairs, 0, 2 );
        next if !defined $v || $v eq '';
        push @q, uri_escape($k) . '=' . uri_escape($v);
    }
    return @q ? "$base?" . join( '&', @q ) : $base;
}

sub _json_block {
    my ($data) = @_;
    my $json = MailInsight::Util::json_encode($data);
    utf8::decode($json);
    $json =~ s{</}{<\\/}g;
    return '<script type="application/json">' . $json . '</script>';
}

# Gráfico de colunas por status (série do Stats::series)
sub chart_bars {
    my ($series) = @_;
    return '<div class="mi-chart" data-kind="bars">' . _json_block( {
        series => [ map { { label => $_->{label}, delivered => $_->{delivered} + 0, failed => $_->{failed} + 0, deferred => $_->{deferred} + 0 } } @$series ],
        labels => { delivered => t('status_delivered'), failed => t('status_failed'), deferred => t('status_deferred'),
                    empty => t('no_data_period'), aria => t('chart_volume') },
    } ) . '</div>';
}

# Barras horizontais: [ { label, value, sub?, href? } ]
sub chart_hbars {
    my ( $rows, $limit ) = @_;
    return '<div class="mi-chart" data-kind="hbars">' . _json_block( {
        rows  => [ map { { label => "$_->{label}", value => $_->{value} + 0, ( $_->{sub} ? ( sub => "$_->{sub}" ) : () ), ( $_->{href} ? ( href => $_->{href} ) : () ) } } @$rows ],
        limit => $limit || 10,
        empty => t('no_data_period'),
    } ) . '</div>';
}

sub asset {
    my ($name) = @_;
    my $dir = $ENV{MI_ASSETS} || MailInsight::share_dir() . '/assets';
    open( my $fh, '<:encoding(UTF-8)', "$dir/$name" ) or return '';
    local $/;
    my $c = <$fh>;
    close $fh;
    $c =~ s{</(script|style)}{<\\/$1}gi;    # não deixa o conteúdo fechar a tag inline
    return $c;
}

sub empty { return '<div class="chart-empty">' . e( $_[0] ) . '</div>' }

1;
