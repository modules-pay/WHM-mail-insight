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
        $subject = $1;
        $subject =~ s/\\(.)/$1/g;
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
