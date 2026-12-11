#!/bin/zsh
# Rebuilds Resources/AppIcon.icns from Resources/Icon/*.svg in one command:
#   16 and 32 px (1×) use the simplified -small art; every other size uses the full art.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swift scripts/render_icon.swift Resources/Icon/glossar-dark.svg "$tmp/big.png"
swift scripts/render_icon.swift Resources/Icon/glossar-dark-small.svg "$tmp/small.png"
set_dir="$tmp/Glossar.iconset"
mkdir -p "$set_dir"
for s in 16 32 128 256 512; do
    for scale in 1 2; do
        px=$((s * scale))
        src="$tmp/big.png"; [ $px -le 32 ] && src="$tmp/small.png"
        name="icon_${s}x${s}"; [ $scale -eq 2 ] && name="${name}@2x"
        sips -z $px $px "$src" --out "$set_dir/$name.png" >/dev/null
    done
done
iconutil -c icns "$set_dir" -o Resources/AppIcon.icns
echo "Wrote Resources/AppIcon.icns"
