#!/usr/bin/env bash
# Adds a menu entry for the Nexus Ascension launcher (this user only).
#   install-desktop-entry.sh <path to the NexusAscension.Launcher file> [icon.png]
# Unzip a release first, then point this script at the launcher file inside it.
set -euo pipefail
exe="$(readlink -f "${1:?usage: $0 <path to NexusAscension.Launcher> [icon.png]}")"
[ -f "$exe" ] || { echo "no such file: $exe" >&2; exit 1; }
[ -x "$exe" ] || chmod +x "$exe"
apps="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
icons="${XDG_DATA_HOME:-$HOME/.local/share}/icons/hicolor/256x256/apps"
mkdir -p "$apps" "$icons"
icon_src="${2:-$(dirname "$0")/../../src/NexusAscension.Launcher/Assets/icon.png}"
[ -f "$icon_src" ] && cp "$icon_src" "$icons/nexus-ascension-launcher.png"
cat > "$apps/nexus-ascension-launcher.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Nexus Ascension
Comment=Sign in and play WildStar on Nexus Ascension
Exec="$exe"
Path=$(dirname "$exe")
Icon=nexus-ascension-launcher
Terminal=false
Categories=Game;
StartupWMClass=NexusAscension.Launcher
DESKTOP
echo "installed $apps/nexus-ascension-launcher.desktop"
