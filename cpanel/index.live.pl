#!/usr/local/cpanel/3rdparty/bin/perl
# Mail Insight - página do cliente no cPanel (tema Jupiter, LiveAPI Perl)
# Instalado em: /usr/local/cpanel/base/frontend/jupiter/mailinsight/index.live.pl
#
# Roda como o usuário da conta. Os dados vêm da UAPI MailInsight::get_stats,
# que usa o AdminBin (root) e devolve só os dados desta conta.

use strict;
use utf8;
use warnings;

use FindBin ();
BEGIN { $ENV{MI_SHARE} = "$FindBin::Bin/share"; }
use lib "$FindBin::Bin/lib";

use Cpanel::LiveAPI ();
use MailInsight::UI::Lang ();
use MailInsight::UI::Html ();
use MailInsight::WHM::Request ();
use MailInsight::CPanel::Page ();

my $cpanel = Cpanel::LiveAPI->new();
my $req    = MailInsight::WHM::Request->new;    # só para ler a query string e os cookies

my $period = $req->q( 'period', '24h' );
$period = '24h' if $period !~ /\A(?:24h|7d|30d|year|total|custom)\z/;
my %args = ( period => $period );
for my $k (qw(from to)) {
    my $v = $req->q($k);
    $args{$k} = $v if $v =~ /\A\d{4}-\d\d-\d\d\z/;
}

# Desbloqueio de destinatário (POST do próprio cliente; o AdminBin confere se o endereço é desta conta).
# A URL do cPanel carrega o token de sessão (cpsess), que protege contra CSRF.
my $flash;
if ( $req->is_post && $req->p('do') eq 'unblock' ) {
    my $r  = $cpanel->uapi( 'MailInsight', 'unblock_recipient', { recipient => $req->p('recipient') } );
    my $cr = ( $r && $r->{cpanelresult} && $r->{cpanelresult}{result} ) || {};
    my $d  = ref $cr->{data} eq 'HASH' ? $cr->{data} : {};
    $flash = { ok => $cr->{status} && $d->{ok} ? 1 : 0, error => $d->{error} // ( ref $cr->{errors} eq 'ARRAY' ? join( ' ', @{ $cr->{errors} } ) : undef ) };
}

my $res    = $cpanel->uapi( 'MailInsight', 'get_stats', \%args );
my $result = ( $res && $res->{cpanelresult} && $res->{cpanelresult}{result} ) || {};
my $data   = ( $result->{status} && ref $result->{data} eq 'HASH' ) ? $result->{data} : undef;
$data->{flash} = $flash if $data && $flash;

# Idioma: ?lang= (salvo em cookie) > cookie > padrão do servidor
my $lang = $req->q('lang');
my @cookie;
if ( $lang ne '' && $MailInsight::UI::Lang::LANGS{$lang} ) {
    @cookie = ("Set-Cookie: mi_lang=$lang; Max-Age=31536000; Path=/; Secure; HttpOnly; SameSite=Lax");
}
else {
    $lang = $req->cookie('mi_lang');
    $lang = ( $data && $data->{language} ) || 'pt_BR' if !$lang || !$MailInsight::UI::Lang::LANGS{$lang};
}
MailInsight::UI::Lang::init($lang);

binmode STDOUT;
my $out = sub { my $s = shift; utf8::encode($s) if utf8::is_utf8($s); print $s; };

# Exportação CSV
my $export = $req->q('export');
if ( $data && $data->{enabled} && ( $export eq 'provider' || $export eq 'mailbox' ) ) {
    print join( "\r\n", 'Content-Type: text/csv; charset=utf-8', qq{Content-Disposition: attachment; filename="mail-insight-$export-$period.csv"}, @cookie ), "\r\n\r\n";
    $out->( MailInsight::CPanel::Page->new($data)->csv($export) );
    $cpanel->end();
    exit 0;
}

print join( "\r\n", 'Content-Type: text/html; charset=utf-8', @cookie ), "\r\n\r\n";
$out->( $cpanel->header( MailInsight::UI::Lang::t('app_name') ) );
$out->( '<style>' . MailInsight::UI::Html::asset('app.css') . '</style>' );

if ( !$data ) {
    my $err = $result->{errors};
    $err = ref $err eq 'ARRAY' ? join( ' ', @$err ) : ( $err // '' );
    $out->( '<div class="mi"><div class="flash bad">' . MailInsight::UI::Html::e( MailInsight::UI::Lang::t('cpanel_error') )
          . '<br><small>' . MailInsight::UI::Html::e($err) . '</small></div></div>' );
}
else {
    $out->( MailInsight::CPanel::Page->new($data)->render );
    $out->( '<script>' . MailInsight::UI::Html::asset('app.js') . '</script>' );
}

$out->( $cpanel->footer() );
$cpanel->end();
exit 0;
