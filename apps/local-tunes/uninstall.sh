#!/usr/bin/env bash
set -euo pipefail

appId=local-tunes
data="${XDG_DATA_HOME:-$HOME/.local/share}"
lib=$HOME/.local/lib/$appId
bin=$HOME/.local/bin
desktop=$data/applications/l-tunes.desktop
icon=$data/icons/hicolor/scalable/apps/l-tunes.svg
cmd=$bin/$appId

info() {
  printf "\033[1;36m[Local Tunes]\033[0m %s\n" "$*"
}

refresh() {
  update-desktop-database -q "$data/applications" 2>/dev/null || true
  gtk-update-icon-cache -q -t "$data/icons/hicolor" 2>/dev/null || true
}

info "Eliminando Local Tunes..."
rm -rf "$lib"
rm -f "$desktop" "$icon" "$cmd"
refresh

info "Listo: Local Tunes fue desinstalado por completo."
info "Tus datos de usuario (biblioteca y ajustes) permanecen en ${data}/${appId}"