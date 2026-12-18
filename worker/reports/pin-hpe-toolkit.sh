#!/bin/sh
# Replace the HPE Storage toolkit with the pinned (compatible) upstream commit and patch it for Linux.
#   usage (inside worker): sh pin-hpe-toolkit.sh [/etc/asbuiltreport/HPEStoragePowerShellToolkit]
set -e
SHA=9811d9b71efcb5acbd58c7ddeb2efe326f82fe09
DIR="${1:-/etc/asbuiltreport/HPEStoragePowerShellToolkit}"
HERE="$(cd "$(dirname "$0")" && pwd)"
rm -rf /tmp/hpe-tk.zip /tmp/hpe-tk
pwsh -NoProfile -c "Invoke-WebRequest 'https://github.com/HewlettPackard/HPEStoragePowerShellToolkit/archive/$SHA.zip' -OutFile /tmp/hpe-tk.zip -ErrorAction Stop; Expand-Archive /tmp/hpe-tk.zip -DestinationPath /tmp/hpe-tk -Force"
SRC=$(ls -d /tmp/hpe-tk/*/ | head -1)
[ -f "$SRC/HPEStorage.psd1" ] || { echo "download failed"; exit 1; }
[ -d "$DIR" ] && mv "$DIR" "$DIR.old.$(date +%s)"
mv "$SRC" "$DIR"
sh "$HERE/patch-hpe-toolkit.sh" "$DIR"
rm -rf /tmp/hpe-tk /tmp/hpe-tk.zip
echo "toolkit pinned to $SHA in $DIR"
