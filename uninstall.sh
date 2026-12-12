#!/bin/bash
# =============================================================================
#  Mail Insight - desinstalador
#
#    sh /usr/local/mailinsight/uninstall.sh           remove o plugin e MANTÉM o banco
#    sh /usr/local/mailinsight/uninstall.sh --purge   remove também o banco e o log
# =============================================================================

if [ -z "${BASH_VERSION:-}" ]; then exec bash "$0" "$@"; fi
set -uo pipefail

APP=/usr/local/mailinsight
DATA=/var/cpanel/mailinsight

PURGE=0
[ "${1:-}" = "--purge" ] && PURGE=1
[ "$(id -u)" -eq 0 ] || { echo "Rode como root."; exit 1; }

echo "==> Parando o serviço"
if command -v systemctl >/dev/null 2>&1 && [ -f /etc/systemd/system/mailinsight.service ]; then
    systemctl disable --now mailinsight >/dev/null 2>&1 || true
    rm -f /etc/systemd/system/mailinsight.service
    systemctl daemon-reload >/dev/null 2>&1 || true
fi
[ -x "$APP/bin/mailinsight" ] && "$APP/bin/mailinsight" stop >/dev/null 2>&1
rm -f /etc/cron.d/mailinsight /etc/logrotate.d/mailinsight /usr/local/sbin/mailinsight

echo "==> Removendo o bloqueio de destinatários do Exim"
if [ -d "$APP/lib" ]; then
    /usr/local/cpanel/3rdparty/bin/perl -I"$APP/lib" -MMailInsight::Exim -e 'binmode STDOUT, ":encoding(UTF-8)"; my $r = MailInsight::Exim::disable(); print $r->{ok} ? "    ok\n" : "    ! $r->{error}\n"' || true
fi
rm -rf /etc/mailinsight

echo "==> Removendo o plugin do cPanel"
if [ -f "$APP/cpanel-plugin.tar.gz" ]; then
    /usr/local/cpanel/scripts/uninstall_plugin "$APP/cpanel-plugin.tar.gz" --theme jupiter >/dev/null 2>&1 || true
fi
rm -rf /usr/local/cpanel/base/frontend/jupiter/mailinsight
rm -f /usr/local/cpanel/Cpanel/API/MailInsight.pm /usr/local/cpanel/whostmgr/addonfeatures/mailinsight
rm -rf /usr/local/cpanel/bin/admin/MailInsight

echo "==> Removendo o plugin do WHM"
/usr/local/cpanel/bin/unregister_appconfig mailinsight >/dev/null 2>&1 || true
rm -rf /usr/local/cpanel/whostmgr/docroot/cgi/mailinsight
rm -f /usr/local/cpanel/whostmgr/docroot/addon_plugins/mailinsight.png /usr/local/cpanel/whostmgr/docroot/templates/mailinsight.tmpl

echo "==> Removendo a aplicação"
rm -rf "$APP"

if [ "$PURGE" -eq 1 ]; then
    echo "==> Removendo o banco e o log"
    rm -rf "$DATA" /var/log/mailinsight.log* /var/run/mailinsightd.pid
else
    echo "    Banco mantido em $DATA (use --purge para apagar)."
fi

echo
echo "Mail Insight removido."
echo "Obs.: suspensões de envio, limites por hora e scripts bloqueados pelo plugin continuam valendo."
