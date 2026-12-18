#!/bin/sh
# Make HPEStoragePowerShellToolkit work on Linux. Idempotent.
#   usage: sh patch-hpe-toolkit.sh /path/to/HPEStoragePowerShellToolkit
# Fixes (upstream bugs):
#  1) typo  SystemCommands.pd1  ->  .ps1
#  2) trailing comma on the Export-ModuleMember line before that dot-source (swallows the next line)
#  3) Windows '\' separators in module paths ($PSScriptRoot\x\y.ps1 and '\HPEStorage.psd1' reloads),
#     which don't resolve on Linux, so the array commands (Get-A9*) never load after Connect-HPESAN
#  4) case mismatch: A9.Scripts (referenced) vs A9.scripts (actual folder); Linux is case-sensitive
set -e
D="${1:?toolkit dir}"
P="$D/HPEStorage.psm1"; C="$D/Connection.ps1"
[ -f "$P" ] && [ -f "$C" ] || { echo "toolkit files not found in $D"; exit 1; }
sed -i -e 's/SystemCommands\.pd1/SystemCommands.ps1/' \
       -e 's/\(Remove-A9FlashCache_CLI\),[[:space:]]*$/\1/' "$P"
# every '\' that follows $PSScriptRoot on the same token becomes '/'
sed -i -E ':a; s#(\$PSScriptRoot[^[:space:]]*)\\#\1/#; ta' "$P"
# '\HPE...psd1' string literals used to rebuild module paths
find "$D" -name '*.ps1' -exec sed -i -e "s#'\\\\HPE#'/HPE#g" {} +
# case-mismatched folder names: reference 'A9.Scripts' -> real directory name
for d in "$D"/*/; do
  real=$(basename "$d")
  case "$real" in A9.scripts) sed -i "s#PSScriptRoot/A9\.Scripts/#PSScriptRoot/A9.scripts/#g" "$P";; esac
done
echo "patched: $(grep -c 'PSScriptRoot/' "$P") dot-source lines, $(grep -c "'/HPE" "$C") module-path literals"
