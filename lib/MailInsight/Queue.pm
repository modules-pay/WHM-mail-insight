package MailInsight::Queue;

# Mail Insight - fila do Exim agrupada por conta
# Lê os arquivos -H do spool diretamente (sem abrir um processo por mensagem).
# Remoção com "exim -Mrm".

use strict;
use utf8;
use warnings;

use Encode ();
use MailInsight ();
use MailInsight::Util ();

use constant EXIM     => $ENV{MI_EXIM_BIN} || '/usr/sbin/exim';
use constant MAX_SCAN => 20000;

my $MSGID = qr/\A[0-9A-Za-z]{6}-[0-9A-Za-z]{6,11}-[0-9A-Za-z]{2,4}\z/;

sub _header_files {
    my $spool = $MailInsight::SPOOL;
    my @files;
    for my $dir ( $spool, glob("$spool/*") ) {
        next if !-d $dir;
        opendir( my $dh, $dir ) or next;
        push @files, map { "$dir/$_" } grep { /-H\z/ } readdir $dh;
        closedir $dh;
        last if @files > MAX_SCAN;
    }
    return @files;
}

sub messages {
    my ( $accounts, $scope ) = @_;
    my %in = $scope ? map { $_ => 1 } @$scope : ();
    my @out;
    for my $f ( _header_files() ) {
        my $m = parse_header( $f, $accounts ) or next;
        next if $scope && ( !defined $m->{cpuser} || !$in{ $m->{cpuser} } );
        push @out, $m;
    }
    return [ sort { $b->{ts} <=> $a->{ts} } @out ];
}

sub group_by_user {
    my ($messages) = @_;
    my %g;
    for my $m (@$messages) {
        my $u = $m->{cpuser} // '-';
        my $x = $g{$u} //= { cpuser => $u, count => 0, frozen => 0, oldest => 9**9**9, recipients => 0 };
        $x->{count}++;
        $x->{frozen}++ if $m->{frozen};
        $x->{recipients} += scalar @{ $m->{recipients} };
        $x->{oldest} = $m->{ts} if $m->{ts} < $x->{oldest};
    }
    return [ sort { $b->{count} <=> $a->{count} } values %g ];
}

sub parse_header {
    my ( $file, $accounts ) = @_;
    open( my $fh, '<:raw', $file ) or return;
    my @lines;
    my $bytes = 0;
    while ( defined( my $l = <$fh> ) ) {
        $bytes += length $l;
        chomp $l;
        push @lines, $l;
        last if $bytes > 65536;
    }
    close $fh;
    return if @lines < 5;

    ( my $id = $lines[0] ) =~ s/-H\z//;
    return if $id !~ $MSGID;
    my ($login) = split / /, $lines[1];
    ( my $sender = lc $lines[2] ) =~ s/[<>]//g;
    my ($ts) = split / /, $lines[3];

    my ( $auth, $frozen ) = ( undef, 0 );
    my $i = 4;
    for ( ; $i < @lines && $lines[$i] =~ /\A-/ ; $i++ ) {
        if    ( $lines[$i] =~ /\A-auth_id (.+)/ ) { $auth = lc $1 }
        elsif ( $lines[$i] =~ /\A-frozen/ )      { $frozen = 1 }
    }
    $i++ while $i < @lines && $lines[$i] !~ /\A\d+\z/;    # árvore de não-destinatários
    my $count = $lines[$i] // 0;
    my @rcpts;
    for my $k ( 1 .. $count ) {
        last if !defined $lines[ $i + $k ];
        ( my $r = lc $lines[ $i + $k ] ) =~ s/ \d+,\d+#\d+\z//;
        push @rcpts, $r;
    }
    my $subject;
    for my $l ( @lines[ $i + $count + 1 .. $#lines ] ) {
        if ( defined $l && $l =~ /\A\d{3}. Subject: (.*)\z/i ) {
            $subject = $1;
            $subject = eval { Encode::decode( 'MIME-Header', $subject ) } // $subject;
            $subject = substr( $subject, 0, 150 );
            last;
        }
    }

    my $cpuser;
    $cpuser = $accounts->user_by_address($auth) if defined $auth;
    $cpuser //= $login if $accounts->is_account($login);
    $cpuser //= $accounts->user_by_address($sender) if $sender ne '';

    return {
        id => $id, ts => $ts + 0, sender => $sender, login => $login, auth => $auth, cpuser => $cpuser,
        frozen => $frozen, recipients => \@rcpts, subject => $subject, bounce => $sender eq '' ? 1 : 0,
    };
}

# "Desiste" das mensagens: o Exim para de tentar e devolve um aviso de erro ao remetente
sub give_up {
    my ( $ids, $actor, $cpuser, $why ) = @_;
    my @ids = grep { /$MSGID/ } @$ids;
    return 0 if !@ids;
    my $n = 0;
    while ( my @chunk = splice( @ids, 0, 100 ) ) {
        my $r = MailInsight::Util::run( [ EXIM, '-Mg', @chunk ], undef, 120 );
        $n += scalar @chunk if $r->{code} == 0;
    }
    MailInsight::Util::audit( $actor, $cpuser, 'queue_give_up', "$n ($why)" ) if $n;
    return $n;
}

# Limpeza automática (serviço, a cada 10 minutos, se ativada nas configurações)
#  - mensagens só para endereços bloqueados    -> desiste (remetente recebe aviso de erro)
#  - mensagens na fila há mais de X horas       -> desiste (remetente recebe aviso de erro)
#  - avisos de erro (bounces) congelados > 12 h -> apaga (não há a quem avisar)
sub autoclean {
    my (%o) = @_;
    require MailInsight::Settings;
    require MailInsight::Blocklist;
    require MailInsight::Collector::Accounts;
    my $now     = $o{now} || time;
    my $max_age = MailInsight::Settings::get_int( 'queue_max_age_hours', 48 );
    my $blocked = MailInsight::Settings::get_bool('queue_clean_blocked') ? MailInsight::Blocklist::blocked_set() : {};
    my $bounces = MailInsight::Settings::get_bool('queue_clean_frozen_bounces');
    my $msgs    = messages( $o{accounts} || MailInsight::Collector::Accounts->new );

    my ( %giveup, %remove, %count );
    for my $m (@$msgs) {
        my $user = $m->{cpuser} // '-';
        my $age  = $now - ( $m->{ts} || $now );
        my @rc   = @{ $m->{recipients} };
        if ( %$blocked && @rc && !grep { !$blocked->{$_} } @rc ) {
            push @{ $giveup{$user}{blocked} }, $m->{id};
        }
        elsif ( $bounces && $m->{bounce} && $m->{frozen} && $age > 12 * 3600 ) {
            push @{ $remove{$user} }, $m->{id};
        }
        elsif ( $max_age > 0 && $age > $max_age * 3600 ) {
            push @{ $giveup{$user}{age} }, $m->{id};
        }
    }
    for my $user ( keys %giveup ) {
        for my $why ( keys %{ $giveup{$user} } ) {
            $count{$why} += give_up( $giveup{$user}{$why}, 'auto', $user eq '-' ? undef : $user, $why );
        }
    }
    for my $user ( keys %remove ) {
        my $r = remove( $remove{$user}, 'auto', $user eq '-' ? undef : $user );
        $count{frozen_bounce} += $r->{removed};
    }
    return \%count;
}

sub remove {
    my ( $ids, $actor, $cpuser ) = @_;
    my @ids = grep { /$MSGID/ } @$ids;
    return { ok => 0, removed => 0, error => 'nenhuma mensagem' } if !@ids;
    my ( $removed, @errors ) = (0);
    while ( my @chunk = splice( @ids, 0, 100 ) ) {
        my $r = MailInsight::Util::run( [ EXIM, '-Mrm', @chunk ], undef, 120 );
        $removed += () = $r->{out} =~ /has been removed/g;
        push @errors, $r->{err} if $r->{code} && $r->{err} ne '';
    }
    MailInsight::Util::audit( $actor, $cpuser, 'queue_remove', "$removed / " . scalar(@$ids) );
    return { ok => $removed > 0 ? 1 : 0, removed => $removed, error => join( '; ', @errors[ 0 .. ( $#errors < 2 ? $#errors : 2 ) ] ) };
}

1;
