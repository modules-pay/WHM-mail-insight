package MailInsight::Collector::Parser;

# Mail Insight - parser de linhas do exim_mainlog
#
# Retorna um hashref por linha relevante ou undef. Tipos:
#   cwd       pasta de quem chamou o sendmail (scripts PHP)
#   in        mensagem recebida para envio ("<=")
#   delivery  entrega / adiamento / falha ("=>", "->", "==", "**")

use strict;
use utf8;
use warnings;

use Time::Local ();
use Encode ();

# IDs antigos (1tXyZa-000Abc-Cd) e novos do Exim 4.97+ (1tXyZa-000abc-12AB)
my $MSGID = qr/[0-9A-Za-z]{6}-[0-9A-Za-z]{6,11}-[0-9A-Za-z]{2,4}/;
my $HEAD  = qr/\A(\d{4})-(\d\d)-(\d\d) (\d\d):(\d\d):(\d\d)(?:\.\d+)?(?: ([+-])(\d\d)(\d\d))?(?: \[(\d+)\])? (.*)\z/s;

my %TS_CACHE;

sub new { return bless {}, shift }

sub parse {
    my ( $self, $line ) = @_;
    $line =~ s/[\r\n]+\z//;
    return if $line eq '' || $line !~ $HEAD;

    my ( $Y, $M, $D, $h, $m, $s, $sign, $oh, $om, $pid, $rest ) = ( $1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11 );
    my $ts = _ts( $Y, $M, $D, $h, $m, $s, $sign, $oh, $om );
    return if !defined $ts;

    # cwd=/home/usuario/public_html/form 3 args: /usr/sbin/sendmail -t -i
    if ( index( $rest, 'cwd=' ) == 0 ) {
        return { type => 'cwd', ts => $ts, pid => $pid, cwd => $1 } if $rest =~ /\Acwd=(.+?) \d+ args: /;
        return;
    }

    return if $rest !~ /\A($MSGID) (<=|=>|->|==|\*\*) (.*)\z/s;
    my ( $msgid, $flag, $body ) = ( $1, $2, $3 );
    return $flag eq '<=' ? _arrival( $ts, $pid, $msgid, $body ) : _delivery( $ts, $msgid, $flag, $body );
}

sub _ts {
    my ( $Y, $M, $D, $h, $m, $s, $sign, $oh, $om ) = @_;
    my $key = "$Y$M$D$h$m$s" . ( $sign // '' ) . ( $oh // '' ) . ( $om // '' );
    return $TS_CACHE{$key} if exists $TS_CACHE{$key};
    %TS_CACHE = () if keys %TS_CACHE > 5000;
    my $t = eval {
        if ( defined $sign ) {
            my $off = ( $oh * 3600 + $om * 60 ) * ( $sign eq '-' ? -1 : 1 );
            Time::Local::timegm( $s, $m, $h, $D, $M - 1, $Y ) - $off;
        }
        else {
            Time::Local::timelocal( $s, $m, $h, $D, $M - 1, $Y );
        }
    };
    return $TS_CACHE{$key} = $t;
}

# Desfaz o escape do Exim: \NNN (octal), \n, \t, \", \\.
# Os bytes são lidos como UTF-8 e, se não forem válidos, como Windows-1252.
# Assuntos no formato MIME (=?UTF-8?B?...?=) também são decodificados.
sub decode_text {
    my ($s) = @_;
    return $s if !defined $s;
    my $bytes = $s;
    utf8::encode($bytes) if utf8::is_utf8($bytes);
    $bytes =~ s/\\(?:([0-7]{3})|(n)|(t)|(.))/defined $1 ? chr( oct $1 ) : defined $2 ? "\n" : defined $3 ? "\t" : $4/ges;
    my $text = eval { Encode::decode( 'UTF-8', $bytes, Encode::FB_CROAK() ) };
    $text = Encode::decode( 'cp1252', $bytes ) if !defined $text;
    if ( $text =~ /=\?[^?]+\?[BbQq]\?[^?]*\?=/ ) {
        my $m = eval { Encode::decode( 'MIME-Header', $text ) };
        $text = $m if defined $m;
    }
    $text =~ s/[\r\n\t]+/ /g;
    return $text;
}

# Recupera assuntos gravados pela versão 1.0.3 ou anterior, que tirava a barra do
# código octal do Exim ("Confirma\347\343o" virou "Confirma347343o").
# Só mexe em códigos de 200 a 377 colados numa letra antes e numa letra (ou fim de
# palavra) depois, e só aceita o resultado se virar letras acentuadas.
sub repair_stripped_octal {
    my ($s) = @_;
    return $s if !defined $s || $s !~ /[A-Za-z][23][0-7]{2}/;
    $s =~ s{([A-Za-z])((?:[23][0-7]{2})+)(?![0-9])(?=([A-Za-z]?))}{
        my ( $prev, $run, $next ) = ( $1, $2, $3 );
        my $bytes = join '', map { chr oct $_ } $run =~ /(\d{3})/g;
        my $txt = eval { Encode::decode( 'UTF-8', $bytes, Encode::FB_CROAK() ) };
        $txt = Encode::decode( 'cp1252', $bytes ) if !defined $txt;
        my $ok = $prev =~ /[a-z]/
          ? $txt =~ /\A[\x{E0}-\x{E3}\x{E7}\x{E9}\x{EA}\x{ED}\x{F1}\x{F3}-\x{F5}\x{FA}\x{FC}]+\z/      # áàâã ç éê í ñ óôõ ú ü
          : $txt =~ /\A[\x{C0}-\x{C3}\x{C7}\x{C9}\x{CA}\x{CD}\x{D1}\x{D3}-\x{D5}\x{DA}\x{DC}\x{E0}-\x{E3}\x{E7}\x{E9}\x{EA}\x{ED}\x{F1}\x{F3}-\x{F5}\x{FA}\x{FC}]+\z/;    # depois de maiúscula: ambas
        # "À"/"à" nunca aparece no meio de palavra; e códigos como "SKU301" (maiúsculas + 1 código
        # no fim da palavra) ficam como estão
        $ok = 0 if $txt =~ /[\x{C0}\x{E0}]/;
        $ok = 0 if $prev =~ /[A-Z]/ && length($run) == 3 && $next eq '';
        $prev . ( $ok ? $txt : $run );
    }ge;
    return $s;
}

# Junta respostas de várias linhas do servidor remoto numa só:
# "550-5.7.27 Texto\n550-5.7.27 continua" -> "550-5.7.27 Texto continua"
sub clean_error {
    my ($e) = @_;
    my @parts = split /\\n|\n/, decode_text_raw($e);
    my $first = shift @parts;
    $first = '' if !defined $first;
    for my $p (@parts) {
        $p =~ s/\A\s*[245]\d\d[ -](?:\d\.\d{1,3}\.\d{1,3}\s+)?//;
        $first .= ' ' . $p if $p =~ /\S/;
    }
    $first =~ s/\s{2,}/ /g;
    $first =~ s/^\s+|\s+$//g;
    return $first;
}

# Como decode_text, mas preserva o \n do Exim para o clean_error separar as linhas
sub decode_text_raw {
    my ($s) = @_;
    my $bytes = $s;
    utf8::encode($bytes) if utf8::is_utf8($bytes);
    $bytes =~ s/\\([0-7]{3})/chr( oct $1 )/ge;
    my $text = eval { Encode::decode( 'UTF-8', $bytes, Encode::FB_CROAK() ) };
    return defined $text ? $text : Encode::decode( 'cp1252', $bytes );
}

sub _field {
    my ( $body, $key ) = @_;
    return $1 if $body =~ / \Q$key\E=(\S+)/;
    return undef;    ## no critic (ProhibitExplicitReturnUndef) - usado dentro de hashes
}

sub _arrival {
    my ( $ts, $pid, $msgid, $body ) = @_;

    # Assunto entre aspas pode conter qualquer coisa: extrai e remove antes do resto
    my $subject;
    if ( $body =~ s/ T="((?:[^"\\]|\\.)*)"// ) {
        $subject = decode_text($1);
    }

    my ($sender) = $body =~ /\A(\S*)/;
    $sender = '' if !defined $sender;

    my @rcpts;
    if ( $body =~ s/ for (.+)\z//s ) {
        for my $r ( split /\s+/, $1 ) {
            $r =~ s/[<>]//g;
            push @rcpts, lc $r if length $r;
        }
    }

    my $auth = _field( $body, 'A' );
    my $mailbox;
    if ( defined $auth ) {
        $mailbox = $auth =~ /:(.*)\z/ ? lc $1 : lc $auth;
    }

    my $ip;
    $ip = $1 if $body =~ / H=[^\[]*\[([0-9A-Fa-f:.]+)\]/;

    return {
        type     => 'in',
        ts       => $ts,
        pid      => $pid,
        msgid    => $msgid,
        sender   => lc $sender,
        user     => _field( $body, 'U' ),
        protocol => _field( $body, 'P' ),
        auth     => $auth,
        mailbox  => $mailbox,
        ip       => $ip,
        size     => ( _field( $body, 'S' ) // 0 ) + 0,
        subject  => $subject,
        rcpts    => \@rcpts,
    };
}

sub _delivery {
    my ( $ts, $msgid, $flag, $body ) = @_;

    my $status = ( $flag eq '=>' || $flag eq '->' ) ? 'delivered' : $flag eq '==' ? 'deferred' : 'failed';

    my ($recipient) = $body =~ /\A(\S*)/;
    $recipient = '' if !defined $recipient;
    $recipient =~ s/:\z//;

    my $orig;
    $orig = lc $1 if $body =~ /\A\S+ <([^>]+)>/;

    my $router    = _field( $body, 'R' );
    my $transport = _field( $body, 'T' );
    my $host;
    if ( $body =~ / H=([^\s\[]+)/ ) {
        $host = lc $1;
        $host =~ s/:\z//;
    }

    my $error;
    if ( $status ne 'delivered' ) {
        my $rq = quotemeta $recipient;
        if ( $body =~ /(?:defer \([^)]*\)|\]|$rq):\s*(.+)\z/s ) { $error = $1 }
        elsif ( $body =~ /: (.+)\z/s ) { $error = $1 }
        if ( defined $error ) {
            # Mantém só a resposta do servidor remoto (ex.: "550 5.1.1 User unknown")
            $error = $1 if $error =~ /:\s*([245]\d\d[ -].*)\z/s;
            $error = clean_error($error);
            $error = substr( $error, 0, 300 );
        }
    }

    my $local = defined $transport
      ? ( $transport !~ /smtp/i ? 1 : 0 )
      : ( !defined $host && $status ne 'failed' && index( $recipient, '@' ) < 0 ? 1 : 0 );

    # Entrega local: Exim registra "=> usuario <caixa@dominio>"
    $recipient = $orig if index( $recipient, '@' ) < 0 && defined $orig;
    $recipient = lc $recipient;

    my $domain;
    $domain = $1 if $recipient =~ /\@([^@]+)\z/;

    return {
        type      => 'delivery',
        ts        => $ts,
        msgid     => $msgid,
        status    => $status,
        recipient => $recipient,
        domain    => $domain,
        orig      => $orig,
        router    => $router,
        transport => $transport,
        local     => $local,
        host      => $host,
        error     => $error,
    };
}

1;
