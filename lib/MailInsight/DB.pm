package MailInsight::DB;

# Mail Insight - conexão SQLite (DBI + DBD::SQLite) e migrações do esquema
#
# Contagem: cada DESTINATÁRIO conta como 1 e-mail (mesma regra do limite por hora
# do cPanel). Status final: delivered ou failed. Deferred é contado à parte.

use strict;
use utf8;
use warnings;

use DBI ();
use MailInsight ();

use constant SCHEMA_VERSION => 4;

my $DBH;

sub dbh {
    return $DBH if $DBH && $DBH->ping;

    my $dir = $MailInsight::DATA_DIR;
    if ( !-d $dir ) {
        require File::Path;
        File::Path::make_path( $dir, { mode => 0700 } );
    }
    chmod 0700, $dir;

    my $file  = MailInsight::db_file();
    my $isnew = !-e $file;

    $DBH = DBI->connect( "dbi:SQLite:dbname=$file", '', '', {
        RaiseError                       => 1,
        PrintError                       => 0,
        AutoCommit                       => 1,
        sqlite_unicode                   => 1,
        sqlite_use_immediate_transaction => 1,
    } ) or die "Não foi possível abrir o banco $file\n";

    # WAL: o coletor grava enquanto o WHM/cPanel leem, sem travar
    $DBH->do('PRAGMA journal_mode = WAL');
    $DBH->do('PRAGMA synchronous = NORMAL');
    $DBH->do('PRAGMA foreign_keys = ON');
    $DBH->sqlite_busy_timeout(10000);

    chmod 0600, $file if $isnew;

    _migrate($DBH);
    return $DBH;
}

sub disconnect {
    if ($DBH) { $DBH->disconnect; undef $DBH; }
    return;
}

# Executa um bloco dentro de uma transação
sub txn {
    my ($code) = @_;
    my $dbh = dbh();
    $dbh->begin_work;
    my @r = eval { $code->($dbh) };
    if ( my $err = $@ ) {
        eval { $dbh->rollback };
        die $err;
    }
    $dbh->commit;
    return wantarray ? @r : $r[0];
}

sub _migrate {
    my ($dbh) = @_;
    $dbh->do('CREATE TABLE IF NOT EXISTS schema_version (version INTEGER NOT NULL)');
    my ($current) = $dbh->selectrow_array('SELECT MAX(version) FROM schema_version');
    $current ||= 0;
    return if $current >= SCHEMA_VERSION;

    my %migrations = ( 1 => \&_migration1, 2 => \&_migration2, 3 => \&_migration3, 4 => \&_migration4 );
    for my $v ( sort { $a <=> $b } keys %migrations ) {
        next if $v <= $current;
        $dbh->begin_work;
        eval {
            $migrations{$v}->($dbh);
            $dbh->do( 'INSERT INTO schema_version (version) VALUES (?)', undef, $v );
            1;
        } or do {
            my $err = $@;
            eval { $dbh->rollback };
            die "Falha na migração $v: $err";
        };
        $dbh->commit;
    }
    return;
}

sub _migration1 {
    my ($dbh) = @_;
    my @sql = (
        # Configurações gerais (chave/valor)
        q{CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT)},

        # Posição de leitura do log (trata rotação pelo inode)
        q{CREATE TABLE collector_state (log_path TEXT PRIMARY KEY, inode INTEGER NOT NULL DEFAULT 0,
            offset INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL DEFAULT 0)},

        # Logs rotacionados já importados
        q{CREATE TABLE backfill_files (file_name TEXT PRIMARY KEY, imported_at INTEGER NOT NULL)},

        # Mapa domínio -> conta -> revenda
        q{CREATE TABLE accounts (cpuser TEXT PRIMARY KEY, owner TEXT NOT NULL DEFAULT 'root',
            main_domain TEXT, updated_at INTEGER NOT NULL DEFAULT 0)},
        q{CREATE TABLE account_domains (domain TEXT PRIMARY KEY, cpuser TEXT NOT NULL)},
        q{CREATE INDEX idx_account_domains_user ON account_domains (cpuser)},

        # Mensagens (linha "<=" do Exim)
        q{CREATE TABLE messages (
            msgid TEXT PRIMARY KEY, ts INTEGER NOT NULL, cpuser TEXT, sender TEXT, mailbox TEXT,
            source TEXT NOT NULL, script TEXT, client_ip TEXT, protocol TEXT,
            size INTEGER NOT NULL DEFAULT 0, subject TEXT, rcpt_count INTEGER NOT NULL DEFAULT 0)},
        q{CREATE INDEX idx_messages_user_ts ON messages (cpuser, ts)},
        q{CREATE INDEX idx_messages_ts ON messages (ts)},

        # Entregas por destinatário
        q{CREATE TABLE deliveries (
            id INTEGER PRIMARY KEY AUTOINCREMENT, msgid TEXT NOT NULL, ts INTEGER NOT NULL, cpuser TEXT,
            recipient TEXT NOT NULL, rcpt_domain TEXT, mx_host TEXT,
            provider TEXT NOT NULL DEFAULT 'outros', status TEXT NOT NULL, error TEXT)},
        q{CREATE INDEX idx_deliveries_user_ts ON deliveries (cpuser, ts)},
        q{CREATE INDEX idx_deliveries_msgid_rcpt ON deliveries (msgid, recipient)},
        q{CREATE INDEX idx_deliveries_ts ON deliveries (ts)},

        # Agregados. dim = all | provider | mailbox | source | script
        q{CREATE TABLE agg_hourly (bucket INTEGER NOT NULL, cpuser TEXT NOT NULL, dim TEXT NOT NULL,
            dim_value TEXT NOT NULL, delivered INTEGER NOT NULL DEFAULT 0, deferred INTEGER NOT NULL DEFAULT 0,
            failed INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (bucket, cpuser, dim, dim_value)) WITHOUT ROWID},
        q{CREATE INDEX idx_agg_hourly_user ON agg_hourly (cpuser, dim, bucket)},
        q{CREATE TABLE agg_daily (day TEXT NOT NULL, cpuser TEXT NOT NULL, dim TEXT NOT NULL,
            dim_value TEXT NOT NULL, delivered INTEGER NOT NULL DEFAULT 0, deferred INTEGER NOT NULL DEFAULT 0,
            failed INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (day, cpuser, dim, dim_value)) WITHOUT ROWID},
        q{CREATE INDEX idx_agg_daily_user ON agg_daily (cpuser, dim, day)},
        q{CREATE TABLE agg_monthly (month TEXT NOT NULL, cpuser TEXT NOT NULL, dim TEXT NOT NULL,
            dim_value TEXT NOT NULL, delivered INTEGER NOT NULL DEFAULT 0, deferred INTEGER NOT NULL DEFAULT 0,
            failed INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (month, cpuser, dim, dim_value)) WITHOUT ROWID},
        q{CREATE INDEX idx_agg_monthly_user ON agg_monthly (cpuser, dim, month)},
        q{CREATE TABLE totals (cpuser TEXT NOT NULL, dim TEXT NOT NULL, dim_value TEXT NOT NULL,
            delivered INTEGER NOT NULL DEFAULT 0, deferred INTEGER NOT NULL DEFAULT 0, failed INTEGER NOT NULL DEFAULT 0,
            first_ts INTEGER, last_ts INTEGER, PRIMARY KEY (cpuser, dim, dim_value)) WITHOUT ROWID},

        # Regras de provedor (editáveis no WHM)
        q{CREATE TABLE provider_rules (id INTEGER PRIMARY KEY AUTOINCREMENT, provider TEXT NOT NULL,
            label TEXT NOT NULL, match_type TEXT NOT NULL, pattern TEXT NOT NULL,
            priority INTEGER NOT NULL DEFAULT 100, enabled INTEGER NOT NULL DEFAULT 1)},
        q{CREATE INDEX idx_provider_rules_type ON provider_rules (match_type, enabled, priority)},

        # Alertas e auditoria
        q{CREATE TABLE alerts (id INTEGER PRIMARY KEY AUTOINCREMENT, ts INTEGER NOT NULL, cpuser TEXT,
            type TEXT NOT NULL, severity TEXT NOT NULL DEFAULT 'warning', message TEXT NOT NULL,
            emailed INTEGER NOT NULL DEFAULT 0, resolved INTEGER NOT NULL DEFAULT 0)},
        q{CREATE INDEX idx_alerts_ts ON alerts (ts)},
        q{CREATE INDEX idx_alerts_user_type ON alerts (cpuser, type, ts)},
        q{CREATE TABLE actions_log (id INTEGER PRIMARY KEY AUTOINCREMENT, ts INTEGER NOT NULL,
            actor TEXT NOT NULL, cpuser TEXT, action TEXT NOT NULL, details TEXT)},
        q{CREATE INDEX idx_actions_log_ts ON actions_log (ts)},

        # Reputação
        q{CREATE TABLE rbl_results (ip TEXT NOT NULL, zone TEXT NOT NULL, listed INTEGER NOT NULL DEFAULT 0,
            answer TEXT, checked_at INTEGER NOT NULL, PRIMARY KEY (ip, zone)) WITHOUT ROWID},
        q{CREATE TABLE dns_auth (domain TEXT PRIMARY KEY, cpuser TEXT, spf TEXT, spf_record TEXT,
            dkim TEXT, dmarc TEXT, dmarc_record TEXT, checked_at INTEGER NOT NULL)},
    );
    $dbh->do($_) for @sql;

    _seed_settings($dbh);
    _seed_provider_rules($dbh);
    return;
}

# 1.0.4: status "discarded" (limite do cPanel), erros de várias linhas numa só e novas configurações
sub _migration2 {
    my ($dbh) = @_;
    $dbh->do(q{UPDATE deliveries SET status = 'discarded'
        WHERE status = 'failed' AND error LIKE '%has exceeded the max %per hour%'});
    my $rows = $dbh->selectall_arrayref(q{SELECT id, error FROM deliveries WHERE error LIKE '%\n%'});
    if (@$rows) {
        require MailInsight::Collector::Parser;
        my $upd = $dbh->prepare('UPDATE deliveries SET error = ? WHERE id = ?');
        $upd->execute( substr( MailInsight::Collector::Parser::clean_error( $_->[1] ), 0, 300 ), $_->[0] ) for @$rows;
    }
    $dbh->do('CREATE INDEX IF NOT EXISTS idx_deliveries_status_ts ON deliveries (status, ts)');
    _seed_settings($dbh);    # acrescenta as configurações novas sem mexer nas existentes
    return;
}

# 1.0.5: recupera acentos dos assuntos antigos e mostra o endereço completo no cPanel
sub _migration3 {
    my ($dbh) = @_;
    require MailInsight::Collector::Parser;
    my $rows = $dbh->selectall_arrayref(q{SELECT msgid, subject FROM messages WHERE subject GLOB '*[A-Za-z][23][0-7][0-7]*'});
    my $upd  = $dbh->prepare('UPDATE messages SET subject = ? WHERE msgid = ?');
    for my $r (@$rows) {
        my $fixed = MailInsight::Collector::Parser::repair_stripped_octal( $r->[1] );
        $upd->execute( $fixed, $r->[0] ) if $fixed ne $r->[1];
    }
    # o cliente precisa ver o endereço exato para corrigir o cadastro
    $dbh->do(q{UPDATE settings SET value = '0' WHERE key = 'cpanel_mask_rcpt'});
    _seed_settings($dbh);
    return;
}

# 1.1.0: bloqueio de destinatários
sub _migration4 {
    my ($dbh) = @_;
    $dbh->do(q{CREATE TABLE IF NOT EXISTS blocked_recipients (
        recipient    TEXT PRIMARY KEY,
        cpuser       TEXT,
        status       TEXT NOT NULL DEFAULT 'blocked',   -- blocked | unblocked
        source       TEXT NOT NULL DEFAULT 'auto',      -- auto | manual
        reason       TEXT,
        failures     INTEGER NOT NULL DEFAULT 0,
        blocked_at   INTEGER NOT NULL,
        expires_at   INTEGER,                           -- NULL = não expira
        unblocked_at INTEGER,
        unblocked_by TEXT
    )});
    $dbh->do('CREATE INDEX IF NOT EXISTS idx_blocked_user ON blocked_recipients (cpuser, status)');
    $dbh->do('CREATE INDEX IF NOT EXISTS idx_deliveries_rcpt_ts ON deliveries (recipient, ts)');
    _seed_settings($dbh);
    return;
}

sub default_settings {
    return (
        language             => 'pt_BR',
        retention_events     => 90,     # dias em messages/deliveries
        retention_hourly     => 30,
        retention_daily      => 730,
        collect_interval     => 60,     # segundos entre coletas do serviço
        daily_hour           => 3,      # hora das tarefas diárias
        alert_email          => '',     # vazio = CONTACTEMAIL do WHM
        cpanel_enabled       => 1,
        cpanel_show_scripts  => 1,
        cpanel_show_messages => 1,
        cpanel_mask_rcpt     => 0,
        count_forwards       => 1,

        alerts_enabled         => 1,
        alert_limit_blocked    => 1,      # cPanel descartou e-mails da conta por limite
        alert_typo_domain      => 1,      # destinatário com domínio provavelmente digitado errado
        alert_hourly_limit     => 500,
        alert_daily_limit      => 3000,
        alert_spike_factor     => 5,
        alert_spike_min        => 100,
        alert_fail_rate        => 30,
        alert_fail_min         => 50,
        alert_multi_ip         => 5,
        alert_new_script_min   => 20,
        alert_cooldown         => 60,
        auto_suspend           => 0,
        auto_suspend_hourly    => 1000,
        auto_suspend_whitelist => '',

        # Bloqueio de destinatários (1.1.0)
        block_enabled        => 1,
        block_threshold      => 3,      # falhas definitivas para bloquear
        block_window_days    => 7,      # janela para contar as falhas
        block_days           => 30,     # duração do bloqueio automático (0 = até desbloquear)
        block_typo_immediate => 1,      # domínio digitado errado: bloqueia na 1ª falha
        alert_recipient_blocked => 1,

        # Limpeza automática da fila (1.1.0)
        queue_clean_enabled        => 0,
        queue_max_age_hours        => 48,  # mensagens mais antigas voltam ao remetente (0 = não)
        queue_clean_blocked        => 1,   # mensagens só para endereços bloqueados voltam ao remetente
        queue_clean_frozen_bounces => 1,   # avisos de erro (bounces) congelados há mais de 12 h são apagados

        rbl_zones        => 'zen.spamhaus.org,b.barracudacentral.org,bl.spamcop.net,psbl.surriel.com,bl.mailspike.net,dnsbl-1.uceprotect.net',
        rbl_enabled      => 1,
        dns_auth_enabled => 1,
        dns_auth_per_run => 300,
        dkim_selector    => 'default',
    );
}

sub _seed_settings {
    my ($dbh) = @_;
    my %d   = default_settings();
    my $sth = $dbh->prepare('INSERT OR IGNORE INTO settings (key, value) VALUES (?, ?)');
    $sth->execute( $_, $d{$_} ) for sort keys %d;
    return;
}

# MX tem prioridade sobre o domínio: um domínio de empresa no Google Workspace também conta como Google.
# Padrões são sufixos.
sub _seed_provider_rules {
    my ($dbh) = @_;
    my @rules = (
        [ 'google',    'Google (Gmail/Workspace)', 'mx', '.google.com' ],
        [ 'google',    'Google (Gmail/Workspace)', 'mx', '.googlemail.com' ],
        [ 'microsoft', 'Microsoft (Outlook/365)',  'mx', '.protection.outlook.com' ],
        [ 'microsoft', 'Microsoft (Outlook/365)',  'mx', '.outlook.com' ],
        [ 'microsoft', 'Microsoft (Outlook/365)',  'mx', '.hotmail.com' ],
        [ 'yahoo',     'Yahoo / AOL',              'mx', '.yahoodns.net' ],
        [ 'apple',     'Apple (iCloud)',           'mx', '.icloud.com' ],
        [ 'uol',       'UOL / BOL',                'mx', '.uol.com.br' ],
        [ 'terra',     'Terra',                    'mx', '.terra.com.br' ],
        [ 'zoho',      'Zoho',                     'mx', '.zoho.com' ],
        [ 'zoho',      'Zoho',                     'mx', '.zoho.eu' ],
        [ 'locaweb',   'Locaweb',                  'mx', '.locaweb.com.br' ],
        [ 'kinghost',  'KingHost',                 'mx', '.kinghost.net' ],
        [ 'titan',     'Titan',                    'mx', '.titan.email' ],
        [ 'proton',    'Proton Mail',              'mx', '.protonmail.ch' ],

        [ 'google',    'Google (Gmail/Workspace)', 'domain', 'gmail.com' ],
        [ 'google',    'Google (Gmail/Workspace)', 'domain', 'googlemail.com' ],
        [ 'microsoft', 'Microsoft (Outlook/365)',  'domain', 'outlook.com' ],
        [ 'microsoft', 'Microsoft (Outlook/365)',  'domain', 'outlook.com.br' ],
        [ 'microsoft', 'Microsoft (Outlook/365)',  'domain', 'hotmail.com' ],
        [ 'microsoft', 'Microsoft (Outlook/365)',  'domain', 'hotmail.com.br' ],
        [ 'microsoft', 'Microsoft (Outlook/365)',  'domain', 'live.com' ],
        [ 'microsoft', 'Microsoft (Outlook/365)',  'domain', 'msn.com' ],
        [ 'yahoo',     'Yahoo / AOL',              'domain', 'yahoo.com' ],
        [ 'yahoo',     'Yahoo / AOL',              'domain', 'yahoo.com.br' ],
        [ 'yahoo',     'Yahoo / AOL',              'domain', 'ymail.com' ],
        [ 'yahoo',     'Yahoo / AOL',              'domain', 'aol.com' ],
        [ 'apple',     'Apple (iCloud)',           'domain', 'icloud.com' ],
        [ 'apple',     'Apple (iCloud)',           'domain', 'me.com' ],
        [ 'apple',     'Apple (iCloud)',           'domain', 'mac.com' ],
        [ 'uol',       'UOL / BOL',                'domain', 'uol.com.br' ],
        [ 'uol',       'UOL / BOL',                'domain', 'bol.com.br' ],
        [ 'terra',     'Terra',                    'domain', 'terra.com.br' ],
        [ 'proton',    'Proton Mail',              'domain', 'proton.me' ],
        [ 'proton',    'Proton Mail',              'domain', 'protonmail.com' ],
    );
    my $sth = $dbh->prepare('INSERT INTO provider_rules (provider, label, match_type, pattern, priority) VALUES (?, ?, ?, ?, ?)');
    my $i   = 0;
    for my $r (@rules) {
        my $prio = ( $r->[2] eq 'mx' ? 0 : 1000 ) + $i++;
        $sth->execute( @$r, $prio );
    }
    return;
}

1;
