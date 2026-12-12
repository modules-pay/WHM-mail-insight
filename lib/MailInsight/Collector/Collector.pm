package MailInsight::Collector::Collector;

# Mail Insight - processa eventos do Exim e grava mensagens, entregas e agregados
#
# Atribuição da conta:
#  1. SMTP autenticado (A=dovecot_login:caixa@dominio) -> dono do domínio (source = smtp_auth)
#  2. Envio local (P=local, U=usuario)                -> usuario (source = php_script se houver cwd, senão local)
#  3. Encaminhamento (=> destino <original@dominio>)   -> dono do domínio original (source = forward)
# Mensagens de entrada, bounces (<>) e envios do sistema (root, mailnull, cpanel) são ignorados.
#
# Contagem por destinatário. Um destinatário adiado várias vezes conta 1 vez em "deferred";
# quando é entregue ou falha, conta em "delivered"/"failed".

use strict;
use utf8;
use warnings;

use MailInsight::DB ();
use MailInsight::Settings ();
use MailInsight::Collector::Parser ();
use MailInsight::Collector::Accounts ();
use MailInsight::Collector::Providers ();
use MailInsight::Collector::Aggregator ();

use constant BATCH_LINES => 2000;

sub new {
    my ($class) = @_;
    my $dbh  = MailInsight::DB::dbh();
    my $self = bless {
        dbh       => $dbh,
        parser    => MailInsight::Collector::Parser->new,
        accounts  => MailInsight::Collector::Accounts->new,
        providers => MailInsight::Collector::Providers->new,
        agg       => MailInsight::Collector::Aggregator->new,
        forwards  => MailInsight::Settings::get_bool('count_forwards'),
        msg       => {},    # msgid => hashref | 0 (ignorada)
        dlv       => {},    # "msgid|rcpt" => [id, status]
        pid_cwd   => {},    # pid => [ts, cwd]
        user_cwd  => {},    # usuario => [ts, cwd]
        batch     => 0,
        lines     => 0,
        messages  => 0,
        deliveries => 0,
    }, $class;

    $self->{ins_msg} = $dbh->prepare(q{INSERT OR IGNORE INTO messages
        (msgid, ts, cpuser, sender, mailbox, source, script, client_ip, protocol, size, subject, rcpt_count)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)});
    $self->{sel_msg} = $dbh->prepare('SELECT cpuser, mailbox, sender, source, script FROM messages WHERE msgid = ?');
    $self->{sel_dlv} = $dbh->prepare('SELECT id, status FROM deliveries WHERE msgid = ? AND recipient = ? ORDER BY id DESC LIMIT 1');
    $self->{ins_dlv} = $dbh->prepare(q{INSERT INTO deliveries
        (msgid, ts, cpuser, recipient, rcpt_domain, mx_host, provider, status, error) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)});
    $self->{upd_dlv} = $dbh->prepare('UPDATE deliveries SET ts = ?, status = ?, mx_host = COALESCE(?, mx_host), provider = ?, error = ? WHERE id = ?');

    $dbh->begin_work;
    return $self;
}

sub accounts { return $_[0]{accounts} }
sub stats    { my $s = shift; return { lines => $s->{lines}, messages => $s->{messages}, deliveries => $s->{deliveries} } }

# Processa uma linha. Retorna 1 quando o lote está cheio (hora de chamar commit).
sub process_line {
    my ( $self, $line ) = @_;
    $self->{lines}++;
    $self->{batch}++;
    if ( my $e = $self->{parser}->parse($line) ) {
        if    ( $e->{type} eq 'cwd' )      { $self->_cwd($e) }
        elsif ( $e->{type} eq 'in' )       { $self->_arrival($e) }
        elsif ( $e->{type} eq 'delivery' ) { $self->_delivery($e) }
    }
    return $self->{batch} >= BATCH_LINES ? 1 : 0;
}

# Grava o lote. $extra roda dentro da mesma transação (ex.: salvar a posição do log).
sub commit {
    my ( $self, $extra ) = @_;
    my $dbh = $self->{dbh};
    $self->{agg}->flush($dbh);
    $extra->($dbh) if $extra;
    $dbh->commit;
    $self->{batch} = 0;

    # limita memória
    $self->{msg}     = {} if keys %{ $self->{msg} } > 50000;
    $self->{dlv}     = {} if keys %{ $self->{dlv} } > 50000;
    $self->{pid_cwd} = {} if keys %{ $self->{pid_cwd} } > 5000;

    $dbh->begin_work;
    return;
}

sub finish {
    my ( $self, $extra ) = @_;
    my $dbh = $self->{dbh};
    $self->{agg}->flush($dbh);
    $extra->($dbh) if $extra;
    $dbh->commit if !$dbh->{AutoCommit};
    return;
}

sub is_local_limit {
    my ($err) = @_;
    return defined $err && $err =~ /has exceeded the max .{0,40}per hour/i ? 1 : 0;
}

sub _cwd {
    my ( $self, $e ) = @_;
    ( my $cwd = $e->{cwd} ) =~ s{/+\z}{};
    return if "$cwd/" !~ m{\A/home\d*/[^/]+/};
    $self->{pid_cwd}{ $e->{pid} } = [ $e->{ts}, $cwd ] if defined $e->{pid};
    my $user = $self->{accounts}->user_by_path($cwd);
    $self->{user_cwd}{$user} = [ $e->{ts}, $cwd ] if defined $user;
    return;
}

sub _find_cwd {
    my ( $self, $pid, $user, $ts ) = @_;
    if ( defined $pid && ( my $c = $self->{pid_cwd}{$pid} ) ) {
        return $c->[1] if $ts - $c->[0] <= 30;
    }
    if ( defined $user && ( my $c = $self->{user_cwd}{$user} ) ) {
        return $c->[1] if $ts - $c->[0] <= 5;
    }
    return;
}

sub _arrival {
    my ( $self, $e ) = @_;
    my $msgid  = $e->{msgid};
    my $sender = $e->{sender};
    my $acc    = $self->{accounts};

    if ( $sender eq '<>' || $sender eq '' ) { $self->{msg}{$msgid} = 0; return; }

    my ( $cpuser, $mailbox, $script, $source ) = ( undef, undef, undef, 'other' );

    if ( defined $e->{auth} ) {
        $mailbox = $e->{mailbox};
        if ( !defined $mailbox || index( $mailbox, '__cpanel__' ) == 0 ) { $self->{msg}{$msgid} = 0; return; }
        $cpuser = $acc->user_by_address($mailbox);
        $source = 'smtp_auth';
    }
    elsif ( defined $e->{user} && ( $e->{protocol} // '' ) =~ /\Alocal/ ) {
        my $user = $e->{user};
        my $cwd  = $self->_find_cwd( $e->{pid}, $user, $e->{ts} );
        if    ( $acc->is_account($user) ) { $cpuser = $user }
        elsif ( defined $cwd )            { $cpuser = $acc->user_by_path($cwd) }    # PHP como "nobody"
        if ( defined $cpuser ) {
            $mailbox = $sender;
            $script  = $cwd;
            $source  = defined $cwd ? 'php_script' : 'local';
        }
    }

    if ( !defined $cpuser ) { $self->{msg}{$msgid} = 0; return; }

    my $subject = defined $e->{subject} ? substr( $e->{subject}, 0, 200 ) : undef;
    $self->{ins_msg}->execute( $msgid, $e->{ts}, $cpuser, $sender, $mailbox, $source, $script,
        $e->{ip}, $e->{protocol}, $e->{size}, $subject, scalar @{ $e->{rcpts} } );
    $self->{messages}++;
    $self->{msg}{$msgid} = { cpuser => $cpuser, mailbox => $mailbox // $sender, source => $source, script => $script };
    return;
}

sub _delivery {
    my ( $self, $e ) = @_;
    my $msgid = $e->{msgid};

    my $msg = $self->{msg}{$msgid};
    if ( !defined $msg ) {
        $self->{sel_msg}->execute($msgid);
        my $row = $self->{sel_msg}->fetchrow_hashref;
        $self->{sel_msg}->finish;
        $msg = $row
          ? { cpuser => $row->{cpuser}, mailbox => $row->{mailbox} // $row->{sender}, source => $row->{source}, script => $row->{script} }
          : 0;
        $self->{msg}{$msgid} = $msg;
    }

    if ( !$msg ) {
        # Encaminhamento: mensagem de fora reenviada para outro servidor
        return if !$self->{forwards} || $e->{local} || !defined $e->{orig} || index( $e->{orig}, '@' ) < 0;
        my $owner = $self->{accounts}->user_by_address( $e->{orig} );
        return if !defined $owner;
        $msg = { cpuser => $owner, mailbox => $e->{orig}, source => 'forward', script => undef };
    }

    my $rcpt = $e->{recipient};
    return if $rcpt eq '';
    my $status   = $e->{status};
    # Descartado pelo próprio cPanel (limite de envios ou de falhas por hora): não chegou a sair
    $status = 'discarded' if $status eq 'failed' && is_local_limit( $e->{error} );
    # Recusado pelo bloqueio de destinatários do Mail Insight (router mailinsight_blocked)
    $status = 'refused' if $status eq 'failed' && ( $e->{error} // '' ) =~ /\AMail Insight:/;
    my $provider = $self->{providers}->classify( $e->{local}, $e->{host}, $e->{domain} );

    # Deduplicação por (mensagem, destinatário)
    my $key      = "$msgid|$rcpt";
    my $existing = $self->{dlv}{$key};
    if ( !defined $existing ) {
        $self->{sel_dlv}->execute( $msgid, $rcpt );
        my $row = $self->{sel_dlv}->fetchrow_arrayref;
        $existing = $row ? [ $row->[0], $row->[1] ] : 0;
        $self->{sel_dlv}->finish;
    }

    if ($existing) {
        my ( $id, $old ) = @$existing;
        return if $old ne 'deferred';    # já finalizado: linha repetida
        $self->{upd_dlv}->execute( $e->{ts}, $status, $e->{host}, $provider, $e->{error}, $id );
        $self->{dlv}{$key} = [ $id, $status ];
        return if $status eq 'deferred';    # novo adiamento não conta de novo
    }
    else {
        $self->{ins_dlv}->execute( $msgid, $e->{ts}, $msg->{cpuser}, $rcpt, $e->{domain}, $e->{host}, $provider, $status, $e->{error} );
        $self->{dlv}{$key} = [ $self->{dbh}->sqlite_last_insert_rowid, $status ];
    }

    $self->{deliveries}++;
    $self->{agg}->add( $e->{ts}, $msg->{cpuser}, ( $status eq 'discarded' || $status eq 'refused' ) ? 'failed' : $status,
        { provider => $provider, mailbox => $msg->{mailbox}, source => $msg->{source}, script => $msg->{script} } );
    return;
}

1;
