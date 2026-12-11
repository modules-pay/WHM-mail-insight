package MailInsight::Collector::LogReader;

# Mail Insight - leitura incremental do exim_mainlog
#
# Guarda inode + posição em collector_state. Quando o log roda (inode muda),
# termina de ler o arquivo antigo (exim_mainlog-AAAAMMDD ou o .gz mais novo)
# a partir da posição salva e depois começa o novo do zero.

use strict;
use utf8;
use warnings;

use File::Basename ();
use IO::Uncompress::Gunzip ();
use MailInsight::DB ();

sub new {
    my ( $class, $collector, $path ) = @_;
    return bless { c => $collector, path => $path }, $class;
}

sub run {
    my ($self) = @_;
    my $path = $self->{path};
    die "Log não encontrado ou sem permissão: $path\n" if !-r $path;
    my @st    = stat($path);
    my $inode = $st[1];
    my $size  = $st[7];

    my $state = $self->_load_state;
    if ( $state && $state->{inode} != $inode ) {
        $self->_finish_rotated( $state->{inode}, $state->{offset}, $state->{updated_at} );
        $state = { inode => $inode, offset => 0 };
    }
    my $offset = $state ? $state->{offset} : 0;
    $offset = 0 if $offset > $size;    # arquivo truncado (copytruncate)

    open( my $fh, '<:raw', $path ) or die "Não foi possível abrir $path: $!\n";
    seek( $fh, $offset, 0 );
    $self->_consume( $fh, $offset, sub { my $pos = shift; return sub { _save_state( $_[0], $path, $inode, $pos ) } } );
    close $fh;
    return;
}

# Lê linhas completas e chama commit a cada lote, salvando a posição na mesma transação.
sub _consume {
    my ( $self, $fh, $offset, $saver ) = @_;
    my $pos = $offset;
    my $c   = $self->{c};
    while ( defined( my $line = <$fh> ) ) {
        last if substr( $line, -1 ) ne "\n";    # linha incompleta: lê na próxima execução
        $pos += length $line;
        utf8::decode($line);
        $c->commit( $saver->($pos) ) if $c->process_line($line);
    }
    $c->commit( $saver->($pos) );
    return;
}

sub _candidates {
    my ($self) = @_;
    my $dir  = File::Basename::dirname( $self->{path} );
    my $base = File::Basename::basename( $self->{path} );
    opendir( my $dh, $dir ) or return ();
    my @f = map { "$dir/$_" } grep { /\A\Q$base\E[-.]/ } readdir $dh;
    closedir $dh;
    return grep { -f $_ } @f;
}

sub _finish_rotated {
    my ( $self, $old_inode, $offset, $since ) = @_;
    my @cand = $self->_candidates;
    my $none = sub { undef };

    # 1) arquivo rotacionado ainda descompactado, com o mesmo inode
    for my $f ( grep { !/\.gz\z/ } @cand ) {
        my @st = stat($f);
        next if !@st || $st[1] != $old_inode;
        open( my $fh, '<:raw', $f ) or return;
        seek( $fh, $offset, 0 );
        $self->_consume( $fh, $offset, sub { $none } );
        close $fh;
        return;
    }

    # 2) .gz mais novo criado depois da última leitura
    my @gz = sort { ( stat $b )[9] <=> ( stat $a )[9] } grep { /\.gz\z/ && ( stat $_ )[9] >= ( $since || 0 ) - 86400 } @cand;
    return if !@gz;
    my $z = IO::Uncompress::Gunzip->new( $gz[0] ) or return;
    my $skipped = 0;
    while ( $skipped < $offset ) {    # avança até a posição salva
        my $line = $z->getline;
        last if !defined $line;
        $skipped += length $line;
    }
    $self->_consume( $z, $offset, sub { $none } );
    $z->close;
    return;
}

sub _load_state {
    my ($self) = @_;
    my $r = MailInsight::DB::dbh()->selectrow_hashref( 'SELECT inode, offset, updated_at FROM collector_state WHERE log_path = ?', undef, $self->{path} );
    return $r;
}

sub _save_state {
    my ( $dbh, $path, $inode, $offset ) = @_;
    $dbh->do( q{INSERT INTO collector_state (log_path, inode, offset, updated_at) VALUES (?, ?, ?, ?)
        ON CONFLICT(log_path) DO UPDATE SET inode = excluded.inode, offset = excluded.offset, updated_at = excluded.updated_at},
        undef, $path, $inode, $offset, time );
    return;
}

# Importa os logs rotacionados (histórico) uma única vez cada.
sub backfill {
    my ( $self, $progress ) = @_;
    my @files = sort { ( stat $a )[9] <=> ( stat $b )[9] } grep { /(?:\.gz|-\d{8}|\.\d+)\z/ } $self->_candidates;
    my $dbh   = MailInsight::DB::dbh();
    my %done  = map { $_->[0] => 1 } @{ $dbh->selectall_arrayref('SELECT file_name FROM backfill_files') };
    my $count = 0;
    my $none  = sub { undef };

    for my $f (@files) {
        my $key = File::Basename::basename($f) . ':' . ( -s $f );
        next if $done{$key};
        $progress->($f) if $progress;
        my $fh;
        if ( $f =~ /\.gz\z/ ) { $fh = IO::Uncompress::Gunzip->new($f) or next; }
        else                  { open( $fh, '<:raw', $f ) or next; }
        $self->_consume( $fh, 0, sub { $none } );
        close $fh;
        $self->{c}->commit( sub {
            $_[0]->do( 'INSERT OR REPLACE INTO backfill_files (file_name, imported_at) VALUES (?, ?)', undef, $key, time );
        } );
        $count++;
    }
    return $count;
}

1;
