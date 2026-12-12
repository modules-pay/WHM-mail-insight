#!/bin/bash
# =============================================================================
#  Mail Insight - instalador / atualizador para cPanel & WHM
#
#  Instalação (como root, no padrão do CSF):
#    cd /usr/src
#    rm -rf mail-insight mail-insight.tgz
#    wget https://github.com/modules-pay/WHM-mail-insight/releases/latest/download/mail-insight.tgz
#    tar -xzf mail-insight.tgz
#    cd mail-insight
#    sh install.sh
#
#  Opções:
#    --skip-backfill   não importa o histórico dos logs antigos do Exim
#    --no-exim         não instala o bloqueio de destinatários no Exim
#                      (dá para ativar depois: mailinsight exim enable)
#
#  Rodar de novo atualiza a instalação e mantém o banco de dados.
# =============================================================================

# "sh install.sh" em sistemas onde sh não é o bash
if [ -z "${BASH_VERSION:-}" ]; then exec bash "$0" "$@"; fi
set -euo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

APP=/usr/local/mailinsight
DATA=/var/cpanel/mailinsight
PERL=/usr/local/cpanel/3rdparty/bin/perl
WHM_CGI=/usr/local/cpanel/whostmgr/docroot/cgi/mailinsight
WHM_ICON=/usr/local/cpanel/whostmgr/docroot/addon_plugins/mailinsight.png
WHM_TMPL=/usr/local/cpanel/whostmgr/docroot/templates/mailinsight.tmpl
CP_THEME=/usr/local/cpanel/base/frontend/jupiter/mailinsight
CP_UAPI=/usr/local/cpanel/Cpanel/API/MailInsight.pm
CP_ADMINBIN=/usr/local/cpanel/bin/admin/MailInsight
CP_FEATURE=/usr/local/cpanel/whostmgr/addonfeatures/mailinsight
SERVICE=/etc/systemd/system/mailinsight.service
LOGROTATE=/etc/logrotate.d/mailinsight
CLI=/usr/local/sbin/mailinsight

SKIP_BACKFILL=0
NO_EXIM=0
for arg in "$@"; do
    case "$arg" in
        --skip-backfill) SKIP_BACKFILL=1 ;;
        --no-exim) NO_EXIM=1 ;;
        *) echo "Opção desconhecida: $arg" >&2; exit 1 ;;
    esac
done

say()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
ok()   { printf '    \033[0;32m✓\033[0m %s\n' "$*"; }
warn() { printf '    \033[0;33m!\033[0m %s\n' "$*"; }
die()  { printf '\033[0;31mErro:\033[0m %s\n' "$*" >&2; exit 1; }

VERSION="$(cat "$SRC/VERSION" 2>/dev/null || echo '?')"
echo
echo "  Mail Insight $VERSION — instalação"
echo

# ----------------------------------------------------------------------------- pré-requisitos
say "Conferindo pré-requisitos"
[ "$(id -u)" -eq 0 ] || die "rode como root."
[ -x /usr/local/cpanel/cpanel ] || die "cPanel & WHM não encontrado neste servidor."
[ -f "$SRC/lib/MailInsight.pm" ] || die "rode o instalador de dentro da pasta extraída (cd mail-insight && sh install.sh)."
[ -x "$PERL" ] || die "Perl do cPanel não encontrado em $PERL."
"$PERL" -MDBI -MDBD::SQLite -e 1 >/dev/null 2>&1 || die "o Perl do cPanel não tem DBI/DBD::SQLite. Rode /usr/local/cpanel/scripts/upcp e tente de novo."
ok "cPanel & WHM, Perl $("$PERL" -e 'printf "%vd", $^V') com DBD::SQLite"

UPGRADE=0
[ -f "$APP/VERSION" ] && UPGRADE=1 && ok "atualizando a versão $(cat "$APP/VERSION")"

# para o serviço durante a cópia
if [ "$UPGRADE" -eq 1 ]; then
    if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet mailinsight 2>/dev/null; then
        systemctl stop mailinsight || true
    elif [ -x "$APP/bin/mailinsight" ]; then
        "$APP/bin/mailinsight" stop >/dev/null 2>&1 || true
    fi
fi

# ----------------------------------------------------------------------------- aplicação
say "Copiando a aplicação para $APP"
mkdir -p "$APP"
rm -rf "$APP/lib" "$APP/share" "$APP/scripts" "$APP/sbin" "$APP/bin"
cp -a "$SRC/lib" "$SRC/share" "$SRC/scripts" "$SRC/sbin" "$SRC/bin" "$APP/"
cp -a "$SRC/VERSION" "$SRC/uninstall.sh" "$APP/"
[ -f "$SRC/README.md" ] && cp -a "$SRC/README.md" "$APP/"
[ -f "$SRC/LICENSE" ] && cp -a "$SRC/LICENSE" "$APP/"
chown -R root:root "$APP"
find "$APP" -type d -exec chmod 0755 {} +
find "$APP" -type f -exec chmod 0644 {} +
chmod 0755 "$APP/sbin/mailinsightd" "$APP/bin/mailinsight" "$APP/uninstall.sh" "$APP"/scripts/*.pl
ln -sf "$APP/bin/mailinsight" "$CLI"
mkdir -p "$DATA"
chmod 0700 "$DATA"
ok "aplicação e comando 'mailinsight'"

# ----------------------------------------------------------------------------- WHM
say "Instalando o plugin no WHM"
mkdir -p "$WHM_CGI" "$(dirname "$WHM_ICON")" "$(dirname "$WHM_TMPL")"
install -o root -g root -m 0755 "$SRC/whm/index.cgi" "$WHM_CGI/index.cgi"
install -o root -g root -m 0644 "$SRC/whm/mailinsight.png" "$WHM_ICON"
install -o root -g root -m 0644 "$SRC/whm/mailinsight.tmpl" "$WHM_TMPL"    # layout do WHM (menu lateral)
install -o root -g root -m 0644 "$SRC/whm/mailinsight.conf" "$APP/mailinsight.conf"
/usr/local/cpanel/bin/register_appconfig "$APP/mailinsight.conf" >/dev/null
ok "WHM → Plugins → Mail Insight"

# ----------------------------------------------------------------------------- cPanel
say "Instalando o plugin no cPanel (tema Jupiter)"
# Tela do cliente: roda como o usuário e leva sua própria cópia das classes de interface
rm -rf "$CP_THEME"
mkdir -p "$CP_THEME/lib/MailInsight/UI" "$CP_THEME/lib/MailInsight/CPanel" "$CP_THEME/lib/MailInsight/WHM"
cp -a "$SRC/lib/MailInsight.pm" "$CP_THEME/lib/"
cp -a "$SRC/lib/MailInsight/Util.pm" "$SRC/lib/MailInsight/Typo.pm" "$CP_THEME/lib/MailInsight/"
cp -a "$SRC/lib/MailInsight/UI/Lang.pm" "$SRC/lib/MailInsight/UI/Html.pm" "$CP_THEME/lib/MailInsight/UI/"
cp -a "$SRC/lib/MailInsight/CPanel/Page.pm" "$CP_THEME/lib/MailInsight/CPanel/"
cp -a "$SRC/lib/MailInsight/WHM/Request.pm" "$CP_THEME/lib/MailInsight/WHM/"
cp -a "$SRC/share" "$CP_THEME/"
install -m 0755 "$SRC/cpanel/index.live.pl" "$CP_THEME/index.live.pl"
chown -R root:root "$CP_THEME"
find "$CP_THEME" -type d -exec chmod 0755 {} +
find "$CP_THEME" -type f ! -name index.live.pl -exec chmod 0644 {} +

# UAPI (roda como o usuário) e AdminBin (roda como root)
install -o root -g root -m 0644 "$SRC/cpanel/uapi/MailInsight.pm" "$CP_UAPI"
mkdir -p "$CP_ADMINBIN"
chown root:root "$CP_ADMINBIN"
chmod 0755 "$CP_ADMINBIN"
install -o root -g root -m 0700 "$SRC/cpanel/adminbin/Stats" "$CP_ADMINBIN/Stats"
install -o root -g root -m 0644 "$SRC/cpanel/adminbin/Stats.conf" "$CP_ADMINBIN/Stats.conf"

# Feature (WHM → Feature Manager)
mkdir -p "$(dirname "$CP_FEATURE")"
echo "mailinsight:Mail Insight" > "$CP_FEATURE"
chmod 0644 "$CP_FEATURE"

# Ícone no grupo "E-mail"
TMP="$(mktemp -d)"
cp "$SRC/cpanel/install.json" "$SRC/cpanel/mailinsight.svg" "$TMP/"
tar -czf "$APP/cpanel-plugin.tar.gz" -C "$TMP" install.json mailinsight.svg
rm -rf "$TMP"
/usr/local/cpanel/scripts/install_plugin "$APP/cpanel-plugin.tar.gz" --theme jupiter >/dev/null
ok "cPanel → E-mail → Mail Insight (feature \"mailinsight\")"

# ----------------------------------------------------------------------------- banco
say "Preparando o banco de dados"
FIRST=0
[ -f "$DATA/data.db" ] || FIRST=1
"$PERL" -I"$APP/lib" -MMailInsight::DB -MMailInsight::Collector::Accounts \
    -e 'MailInsight::DB::dbh(); MailInsight::Collector::Accounts->new(force => 1);'
chmod 0600 "$DATA/data.db"
ok "$DATA/data.db"

if [ "$FIRST" -eq 1 ] && [ "$SKIP_BACKFILL" -eq 0 ]; then
    say "Importando o histórico dos logs do Exim (pode levar alguns minutos)"
    "$PERL" "$APP/scripts/backfill.pl" || warn "a importação falhou; rode depois: mailinsight backfill"
fi

# ----------------------------------------------------------------------------- serviço
say "Configurando o serviço mailinsight"
cat > "$LOGROTATE" <<'EOF'
/var/log/mailinsight.log {
    weekly
    rotate 4
    compress
    missingok
    notifempty
    copytruncate
}
EOF
chmod 0644 "$LOGROTATE"

if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    install -o root -g root -m 0644 "$SRC/systemd/mailinsight.service" "$SERVICE"
    systemctl daemon-reload
    systemctl enable mailinsight >/dev/null 2>&1
    systemctl restart mailinsight
    sleep 2
    systemctl is-active --quiet mailinsight && ok "systemd: mailinsight ativo (inicia junto com o servidor)" \
        || warn "o serviço não subiu; veja: journalctl -u mailinsight -n 50"
    rm -f /etc/cron.d/mailinsight
else
    "$APP/bin/mailinsight" start
    cat > /etc/cron.d/mailinsight <<EOF
# Mail Insight - inicia o serviço no boot e o mantém rodando (servidor sem systemd)
@reboot root $APP/bin/mailinsight start >/dev/null 2>&1
*/5 * * * * root $APP/bin/mailinsight start >/dev/null 2>&1
EOF
    chmod 0644 /etc/cron.d/mailinsight
    ok "serviço iniciado (sem systemd: vigiado pelo cron)"
fi

# ----------------------------------------------------------------------------- Exim
say "Conferindo o log do Exim"
if [ -f /etc/exim.conf ]; then
    if grep -Eq '^\s*log_selector\s*=.*\+arguments' /etc/exim.conf; then
        ok "+arguments ativo (identifica a pasta dos scripts PHP)"
    else
        warn "o Exim não registra +arguments: envios de scripts PHP aparecerão sem a pasta."
        warn "Para ativar: WHM → Exim Configuration Manager → Advanced Editor → log_selector, inclua +arguments."
    fi
    if grep -Eq '^\s*log_selector\s*=.*\+subject' /etc/exim.conf; then
        ok "+subject ativo"
    else
        warn "o Exim não registra o assunto (+subject); a coluna Assunto ficará vazia."
    fi
fi

say "Bloqueio de destinatários no Exim"
install -d -o root -g root -m 0755 /etc/mailinsight
"$PERL" -I"$APP/lib" -MMailInsight::Blocklist -e 'MailInsight::Blocklist::write_file()' && chmod 0644 /etc/mailinsight/blocked_recipients
if [ ! -x /usr/local/cpanel/scripts/buildeximconf ]; then
    warn "buildeximconf não encontrado; integração com o Exim não instalada."
elif [ "$NO_EXIM" -eq 1 ]; then
    warn "pulado (--no-exim). Para ativar depois: mailinsight exim enable"
else
    "$PERL" -Mutf8 -I"$APP/lib" -MMailInsight::Settings -MMailInsight::Exim -e 'binmode STDOUT, ":encoding(UTF-8)";
        if ( MailInsight::Settings::get( "exim_integration", "1" ) eq "0" ) { print "    ! desativado pelo administrador (para ligar: mailinsight exim enable)\n"; exit 0 }
        if ( MailInsight::Exim::status()->{active} ) { print "    \e[0;32m✓\e[0m router mailinsight_blocked já ativo\n"; exit 0 }
        my $r = MailInsight::Exim::enable();
        if ( $r->{ok} ) { print "    \e[0;32m✓\e[0m router mailinsight_blocked ativo (autoteste: " . ( $r->{selftest} ? "ok" : "verifique com: mailinsight exim status" ) . ")\n" }
        else { print "    ! não foi possível ativar: $r->{error}\n" }
    ' || warn "falha ao configurar o Exim; rode: mailinsight exim status"
fi

echo
say "Mail Insight $VERSION instalado."
echo "    WHM:     Plugins → Mail Insight"
echo "    cPanel:  E-mail → Mail Insight (libere por plano em WHM → Feature Manager)"
echo "    Comando: mailinsight status | collect | logs | update"
echo "    Remover: sh $APP/uninstall.sh"
echo
