package MailInsight::Exim;

# Mail Insight - integração com o Exim do cPanel (bloqueio de destinatários)
#
# Acrescenta um router no início da seção @ROUTERSTART@ do /etc/exim.conf.local,
# que é o arquivo oficial de personalização do Exim no cPanel (o mesmo que o
# "Exim Configuration Manager → Advanced Editor" grava). O cPanel mantém essa
# personalização nas atualizações.
#
# O router recusa envios para fora do servidor cujo destinatário esteja em
# /etc/mailinsight/blocked_recipients. Ele roda antes da entrega: a mensagem não
# vai para a fila e não conta para o limite de falhas por hora do cPanel.
#
# enable()  faz backup, insere o bloco, roda o buildeximconf, confere e reinicia o Exim.
#           Se algo falhar, restaura o backup e reconstrói a configuração anterior.

use strict;
use utf8;
use warnings;

use MailInsight::Util ();
use MailInsight::Blocklist ();

our $LOCAL   = $ENV{MI_EXIM_LOCAL}    || '/etc/exim.conf.local';
our $CONF    = $ENV{MI_EXIM_CONF}     || '/etc/exim.conf';
our $BUILD   = $ENV{MI_BUILDEXIMCONF} || '/usr/local/cpanel/scripts/buildeximconf';
our $RESTART = $ENV{MI_RESTART_EXIM}  || '/usr/local/cpanel/scripts/restartsrv_exim';
our $EXIM    = $ENV{MI_EXIM_BIN}      || '/usr/sbin/exim';

use constant BEGIN_MARK => '# BEGIN mailinsight';
use constant END_MARK   => '# END mailinsight';
use constant SELFTEST   => 'mailinsight-selftest@example.com';

my @SECTIONS = qw(@AUTH@ @BEGINACL@ @CONFIG@ @DIRECTOREND@ @DIRECTORMIDDLE@ @DIRECTORSTART@ @ENDACL@
  @POSTMAILCOUNT@ @PREDOTFORWARD@ @PREFILTER@ @PREROUTERS@ @PREVALIASSWITCH@ @PREVIRTUALUSER@
  @RETRYEND@ @RETRYSTART@ @REWRITE@ @ROUTEREND@ @ROUTERSTART@ @TRANSPORTEND@ @TRANSPORTMIDDLE@ @TRANSPORTSTART@);

sub router_block {
    my $file = $MailInsight::Blocklist::FILE;
    my $test = SELFTEST;
    return join( "\n",
        BEGIN_MARK . ' (gerado pelo Mail Insight; removido na desinstalacao)',
        'mailinsight_blocked:',
        '  driver = redirect',
        '  domains = ! +local_domains',
        '  condition = ${if or{ {eq{${lc:$local_part@$domain}}{' . $test . '}} '
          . '{and{ {exists{' . $file . '}} {bool{${lookup{${lc:$local_part@$domain}}lsearch{' . $file . '}{yes}{no}}}} }} }{yes}{no}}',
        '  allow_fail',
        '  data = :fail: Mail Insight: envio para este endereco bloqueado no servidor apos falhas repetidas (endereco ou dominio inexistente). Corrija o endereco.',
        '  no_more',
        END_MARK, '' );
}

sub _read  { my $f = shift; open( my $fh, '<', $f ) or return undef; local $/; my $c = <$fh>; close $fh; return $c }
sub _write { my ( $f, $c ) = @_; open( my $fh, '>', $f ) or return 0; print {$fh} $c; close $fh; return 1 }

sub _strip {
    my ($c) = @_;
    my ( $b, $e ) = ( quotemeta(BEGIN_MARK), quotemeta(END_MARK) );
    $c =~ s/^$b[^\n]*\n.*?^$e[^\n]*\n?//msg;
    return $c;
}

sub status {
    my $local = _read($LOCAL) // '';
    my $conf  = _read($CONF)  // '';
    return {
        configured => index( $local, BEGIN_MARK ) >= 0 ? 1 : 0,
        active     => $conf =~ /^mailinsight_blocked:/m ? 1 : 0,
        file       => -e $MailInsight::Blocklist::FILE ? 1 : 0,
    };
}

sub _build {
    my $r = MailInsight::Util::run( [$BUILD], undef, 300 );
    return { ok => $r->{code} == 0 ? 1 : 0, out => $r->{out} . $r->{err} };
}

sub enable {
    my $orig = _read($LOCAL);
    my $content = defined $orig ? _strip($orig) : join( "\n", @SECTIONS ) . "\n";
    $content .= "\n" if $content ne '' && $content !~ /\n\z/;
    $content .= "\@ROUTERSTART\@\n" if $content !~ /^\@ROUTERSTART\@\s*$/m;
    my $block = router_block();
    $content =~ s/^(\@ROUTERSTART\@[^\n]*\n)/$1$block/m;

    MailInsight::Blocklist::write_file() if !-e $MailInsight::Blocklist::FILE;
    my $backup = "$LOCAL.mailinsight-backup";
    _write( $backup, $orig ) if defined $orig;

    _write( $LOCAL, $content ) or return { ok => 0, error => "não foi possível gravar $LOCAL" };
    my $b = _build();
    my $st = status();
    if ( !$b->{ok} || !$st->{active} ) {
        # desfaz: volta o arquivo anterior e reconstrói
        if ( defined $orig ) { _write( $LOCAL, $orig ); } else { unlink $LOCAL; }
        _build();
        return { ok => 0, error => 'o buildeximconf recusou a configuração; nada foi alterado. ' . substr( $b->{out}, -400 ) };
    }
    MailInsight::Util::run( [$RESTART], undef, 120 );
    my $t = selftest();
    return { ok => 1, selftest => $t->{ok}, detail => $t->{out} };
}

sub disable {
    my $orig = _read($LOCAL);
    return { ok => 1 } if !defined $orig || index( $orig, BEGIN_MARK ) < 0;
    _write( $LOCAL, _strip($orig) ) or return { ok => 0, error => "não foi possível gravar $LOCAL" };
    my $b = _build();
    MailInsight::Util::run( [$RESTART], undef, 120 );
    return { ok => $b->{ok}, error => $b->{ok} ? '' : substr( $b->{out}, -400 ) };
}

# Confere, sem enviar nada, se o Exim recusa o endereço de teste
sub selftest {
    my $r = MailInsight::Util::run( [ $EXIM, '-bt', SELFTEST ], undef, 30 );
    my $out = $r->{out} . $r->{err};
    return { ok => $out =~ /Mail Insight/ ? 1 : 0, out => $out };
}

1;
