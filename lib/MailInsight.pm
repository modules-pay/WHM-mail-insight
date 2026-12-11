package MailInsight;

# Mail Insight - configuração central (caminhos e versão)
#
# Todos os caminhos podem ser trocados por variáveis de ambiente MI_* (usado nos testes).

use strict;
use utf8;
use warnings;

our $VERSION = '1.0.1';

our $HOME        = $ENV{MI_HOME}        || '/usr/local/mailinsight';
our $DATA_DIR    = $ENV{MI_DATA_DIR}    || '/var/cpanel/mailinsight';
our $EXIM_LOG    = $ENV{MI_EXIM_LOG}    || '/var/log/exim_mainlog';
our $USERDOMAINS = $ENV{MI_USERDOMAINS} || '/etc/userdomains';
our $OWNERS      = $ENV{MI_OWNERS}      || '/etc/trueuserowners';
our $RESELLERS   = $ENV{MI_RESELLERS}   || '/var/cpanel/resellers';
our $SPOOL       = $ENV{MI_SPOOL}       || '/var/spool/exim/input';
our $SENDMAIL    = $ENV{MI_SENDMAIL}    || '/usr/sbin/sendmail';
our $LOG_FILE    = $ENV{MI_LOG_FILE}    || '/var/log/mailinsight.log';

sub db_file   { return "$DATA_DIR/data.db" }
sub share_dir { return $ENV{MI_SHARE} || "$HOME/share" }

1;
