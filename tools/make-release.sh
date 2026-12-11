#!/bin/bash
# =============================================================================
#  Mail Insight - gera o pacote de distribuição dist/mail-insight.tgz
#  (uma pasta "mail-insight/" com tudo que o install.sh precisa)
#
#    bash tools/make-release.sh
#
#  O GitHub Actions roda este script sozinho quando você publica uma tag vX.Y.Z.
# =============================================================================
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VERSION="$(cat VERSION)"
PMVER="$(perl -ne 'print $1 if /our \$VERSION = .([\d.]+)./' lib/MailInsight.pm)"
[ "$VERSION" = "$PMVER" ] || { echo "VERSION ($VERSION) diferente de lib/MailInsight.pm ($PMVER)"; exit 1; }

STAGE="$(mktemp -d)"
DEST="$STAGE/mail-insight"
mkdir -p "$DEST"
cp -a bin sbin lib share scripts whm cpanel systemd "$DEST/"
cp -a install.sh uninstall.sh VERSION README.md LICENSE CHANGELOG.md "$DEST/"
find "$DEST" -name '.DS_Store' -delete
chmod 0755 "$DEST/install.sh" "$DEST/uninstall.sh" "$DEST/bin/mailinsight" "$DEST/sbin/mailinsightd" \
    "$DEST/whm/index.cgi" "$DEST/cpanel/index.live.pl" "$DEST/cpanel/adminbin/Stats" "$DEST"/scripts/*.pl

mkdir -p dist
tar -czf dist/mail-insight.tgz -C "$STAGE" mail-insight
rm -rf "$STAGE"
( cd dist && sha256sum mail-insight.tgz > mail-insight.tgz.sha256 )
echo "dist/mail-insight.tgz ($VERSION) pronto."
