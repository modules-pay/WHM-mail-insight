package MailInsight::Util;

# Mail Insight - utilidades: execução de comandos sem shell, JSON, trava, auditoria

use strict;
use utf8;
use warnings;

use Fcntl qw(:flock);
use IPC::Open3 ();
use Symbol ();
use POSIX ();
use MailInsight ();

# ---------------------------------------------------------------- JSON
my $JSON;
sub json {
    return $JSON if $JSON;
    if ( eval { require Cpanel::JSON::XS; 1 } ) {
        $JSON = Cpanel::JSON::XS->new->utf8->canonical;
    }
    else {
        require JSON::PP;
        $JSON = JSON::PP->new->utf8->canonical;
    }
    return $JSON;
}
sub json_encode { return json()->encode( $_[0] ) }
sub json_decode { my $r = eval { json()->decode( $_[0] ) }; return $r }

# ---------------------------------------------------------------- exec
# run(\@cmd, $stdin, $timeout) -> { code, out, err }
sub run {
    my ( $cmd, $stdin, $timeout ) = @_;
    $timeout ||= 60;
    my ( $in, $out, $err ) = ( Symbol::gensym(), Symbol::gensym(), Symbol::gensym() );
    my $pid = eval { IPC::Open3::open3( $in, $out, $err, @$cmd ) };
    return { code => 127, out => '', err => "falha ao executar $cmd->[0]: $@" } if !$pid;

    if ( defined $stdin ) {
        utf8::encode($stdin) if utf8::is_utf8($stdin);
        print {$in} $stdin;
    }
    close $in;

    my ( $o, $e ) = ( '', '' );
    my $ok = eval {
        local $SIG{ALRM} = sub { die "timeout\n" };
        alarm $timeout;
        # lê stdout e stderr sem travar
        require IO::Select;
        my $sel = IO::Select->new( $out, $err );
        while ( my @ready = $sel->can_read ) {
            for my $fh (@ready) {
                my $buf;
                my $n = sysread( $fh, $buf, 65536 );
                if ( !$n ) { $sel->remove($fh); next; }
                if   ( $fh == $out ) { $o .= $buf }
                else                 { $e .= $buf }
            }
        }
        waitpid( $pid, 0 );
        alarm 0;
        1;
    };
    if ( !$ok ) {
        kill 9, $pid;
        waitpid( $pid, 0 );
        return { code => 124, out => $o, err => $e . "\nTempo esgotado" };
    }
    return { code => $? >> 8, out => $o, err => $e };
}

# ---------------------------------------------------------------- trava
sub lock {
    my ($name) = @_;
    my $dir = $MailInsight::DATA_DIR;
    if ( !-d $dir ) { require File::Path; File::Path::make_path( $dir, { mode => 0700 } ); }
    open( my $fh, '>>', "$dir/$name.lock" ) or return;
    if ( !flock( $fh, LOCK_EX | LOCK_NB ) ) { close $fh; return; }
    truncate $fh, 0;
    print {$fh} $$;
    return $fh;    # a trava dura enquanto o handle existir
}

# ---------------------------------------------------------------- auditoria
sub audit {
    my ( $actor, $cpuser, $action, $details ) = @_;
    require MailInsight::DB;
    $details = '' if !defined $details;
    $details = substr( $details, 0, 1000 );
    MailInsight::DB::dbh()->do( 'INSERT INTO actions_log (ts, actor, cpuser, action, details) VALUES (?, ?, ?, ?, ?)',
        undef, time, $actor, $cpuser, $action, $details );
    return;
}

sub audit_recent {
    my ( $scope, $limit, $cpuser ) = @_;
    require MailInsight::DB;
    my $sql = 'SELECT * FROM actions_log WHERE 1 = 1';
    my @p;
    if ( defined $cpuser ) { $sql .= ' AND cpuser = ?'; push @p, $cpuser; }
    elsif ($scope) {
        return [] if !@$scope;
        $sql .= ' AND cpuser IN (' . join( ',', ('?') x @$scope ) . ')';
        push @p, @$scope;
    }
    $sql .= ' ORDER BY ts DESC, id DESC LIMIT ' . ( ( $limit || 100 ) + 0 );
    return MailInsight::DB::dbh()->selectall_arrayref( $sql, { Slice => {} }, @p );
}

# ---------------------------------------------------------------- datas
sub ymd { return POSIX::strftime( '%Y-%m-%d', localtime( $_[0] ) ) }
sub ym  { return POSIX::strftime( '%Y-%m', localtime( $_[0] ) ) }

# Primeiro dia do mês, N meses atrás (YYYY-MM)
sub months_ago {
    my ( $n, $now ) = @_;
    my @t = localtime( $now || time );
    my $y = $t[5] + 1900;
    my $m = $t[4] + 1 - $n;
    while ( $m < 1 ) { $m += 12; $y--; }
    return sprintf( '%04d-%02d', $y, $m );
}

sub read_lines {
    my ($file) = @_;
    open( my $fh, '<', $file ) or return ();
    my @l = <$fh>;
    close $fh;
    chomp @l;
    return @l;
}

sub log_msg {
    my ($msg) = @_;
    if ( open( my $fh, '>>:encoding(UTF-8)', $MailInsight::LOG_FILE ) ) {
        print {$fh} POSIX::strftime( '[%Y-%m-%d %H:%M:%S] ', localtime ) . $msg . "\n";
        close $fh;
    }
    return;
}

1;
