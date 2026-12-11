package MailInsight::WHM::Request;

# Mail Insight - requisição/resposta CGI (sem dependências: lê QUERY_STRING,
# STDIN e HTTP_COOKIE do ambiente e imprime os cabeçalhos)

use strict;
use utf8;
use warnings;

sub new {
    my ($class) = @_;
    my $self = bless { get => {}, post => {}, cookies => {}, headers => [], sent => 0 }, $class;
    $self->{method} = uc( $ENV{REQUEST_METHOD} || 'GET' );
    _parse( $ENV{QUERY_STRING} // '', $self->{get} );

    if ( $self->{method} eq 'POST' && ( $ENV{CONTENT_TYPE} // '' ) =~ m{\Aapplication/x-www-form-urlencoded} ) {
        my $len = int( $ENV{CONTENT_LENGTH} || 0 );
        if ( $len > 0 && $len < 5 * 1024 * 1024 ) {
            my $body = '';
            binmode STDIN;
            while ( length($body) < $len ) {
                my $n = read( STDIN, $body, $len - length($body), length($body) );
                last if !$n;
            }
            _parse( $body, $self->{post} );
        }
    }
    for my $c ( split /;\s*/, $ENV{HTTP_COOKIE} // '' ) {
        my ( $k, $v ) = split /=/, $c, 2;
        next if !defined $v;
        $self->{cookies}{$k} = _unescape($v);
    }
    return $self;
}

sub _unescape {
    my ($s) = @_;
    $s =~ tr/+/ /;
    $s =~ s/%([0-9A-Fa-f]{2})/chr(hex $1)/ge;
    utf8::decode($s);
    return $s;
}

sub _parse {
    my ( $str, $into ) = @_;
    for my $pair ( split /[&;]/, $str ) {
        next if $pair eq '';
        my ( $k, $v ) = split /=/, $pair, 2;
        $k = _unescape($k);
        $v = _unescape( $v // '' );
        push @{ $into->{$k} }, $v;
    }
    return;
}

sub method  { return $_[0]{method} }
sub is_post { return $_[0]{method} eq 'POST' }
sub cookie  { return $_[0]{cookies}{ $_[1] } }

sub q {
    my ( $self, $k, $def ) = @_;
    my $v = $self->{get}{$k};
    return defined $v ? _trim( $v->[-1] ) : ( defined $def ? $def : '' );
}

sub p {
    my ( $self, $k, $def ) = @_;
    my $v = $self->{post}{$k};
    return defined $v ? _trim( $v->[-1] ) : ( defined $def ? $def : '' );
}

sub p_all {
    my ( $self, $k ) = @_;
    return grep { $_ ne '' } map { _trim($_) } @{ $self->{post}{$k} || [] };
}

# todos os campos POST com prefixo "s[" -> { chave => valor }
sub p_group {
    my ( $self, $prefix ) = @_;
    my %out;
    for my $k ( keys %{ $self->{post} } ) {
        $out{$1} = $self->{post}{$k}[-1] if $k =~ /\A\Q$prefix\E\[([a-z0-9_]+)\]\z/;
    }
    return \%out;
}

sub get_params { my $s = shift; return { map { $_ => $s->{get}{$_}[-1] } keys %{ $s->{get} } } }

sub _trim { my $s = shift; $s =~ s/^\s+|\s+$//g; return $s }

sub header { push @{ $_[0]{headers} }, $_[1]; return }

sub set_cookie {
    my ( $self, $name, $value ) = @_;
    $self->header("Set-Cookie: $name=$value; Max-Age=31536000; Path=/; Secure; HttpOnly; SameSite=Lax");
    return;
}

sub send {
    my ( $self, $body, $type ) = @_;
    $type ||= 'text/html; charset=utf-8';
    binmode STDOUT;
    if ( !$self->{sent} ) {
        print join( "\r\n", "Content-Type: $type", 'X-Frame-Options: SAMEORIGIN', 'Cache-Control: no-store', @{ $self->{headers} } ), "\r\n\r\n";
        $self->{sent} = 1;
    }
    utf8::encode($body) if utf8::is_utf8($body);
    print $body;
    return;
}

# Página dentro do layout do WHM (menu lateral, topo e rodapé), como o CSF faz:
# o conteúdo vai para o template whostmgr/docroot/templates/mailinsight.tmpl, que usa
# master_templates/master.tmpl. Sem o template (fora do cPanel), envia uma página completa.
our $TEMPLATE = 'mailinsight.tmpl';

sub send_whm {
    my ( $self, $title, $inner, $lang ) = @_;
    my $bytes = $inner;
    utf8::encode($bytes) if utf8::is_utf8($bytes);

    my $tmpl = "/usr/local/cpanel/whostmgr/docroot/templates/$TEMPLATE";
    if ( !$ENV{MI_NO_WHM_CHROME} && -f $tmpl ) {
        my $ok = eval {
            require Cpanel::Template;
            binmode STDOUT;
            if ( !$self->{sent} ) {
                print join( "\r\n", 'Content-Type: text/html; charset=utf-8', 'X-Frame-Options: SAMEORIGIN', 'Cache-Control: no-store', @{ $self->{headers} } ), "\r\n\r\n";
                $self->{sent} = 1;
            }
            Cpanel::Template::process_template( 'whostmgr', {
                template_file => $TEMPLATE,
                print         => 1,
                data          => { html => $bytes },
            } );
            1;
        };
        return if $ok;
        return $self->send($inner) if !$self->{sent};    # o template falhou antes de imprimir
        print $bytes;                                     # cabeçalho já saiu: entrega só o conteúdo
        return;
    }

    my $t = $title;
    $t =~ s/&/&amp;/g;
    $t =~ s/</&lt;/g;
    $self->send( qq{<!DOCTYPE html><html lang="$lang"><head><meta charset="utf-8">}
          . qq{<meta name="viewport" content="width=device-width, initial-scale=1"><title>$t</title></head>}
          . qq{<body class="mi-page">$inner</body></html>} );
    return;
}

# Redireciona para outra página do plugin (URL relativa mantém o cpsess)
sub redirect {
    my ( $self, $url ) = @_;
    ( my $h = $url ) =~ s/&/&amp;/g;
    $h =~ s/"/&quot;/g;
    ( my $js = $url ) =~ s/(["\\<])/sprintf('\\u%04x', ord $1)/ge;
    $self->send( qq{<!DOCTYPE html><html><head><meta http-equiv="refresh" content="0;url=$h">}
          . qq{<script>location.replace("$js");</script></head><body><a href="$h">&rarr;</a></body></html>} );
    return;
}

1;
