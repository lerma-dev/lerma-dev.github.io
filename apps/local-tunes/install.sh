#!/usr/bin/env bash
set -euo pipefail

RELEASE_TAG="linux-v1.0.2"
BASE_URL="https://lerma-dev.github.io/apps/local-tunes"
REPO_URL="https://github.com/lerma-dev/local-tunes-desktop/releases/download"

# Verifiacr arquitecura del sistema
arch="$(uname -m)"
case "$arch" in
  x86_64|amd64)
    PKG_ARCH="x86_64"
    ;;
  aarch64|arm64)
    PKG_ARCH="aarch64"
    ;;
  *)
    printf "\033[1;31m[Error]\033[0m Arquitectura no soportada: %s (se requiere x86_64 o aarch64).\n" "$arch" >&2
    exit 1
    ;;
esac

# Rutas de archivos a extraer
TARBALL_NAME="LocalTunes-${PKG_ARCH}.tar.gz"
TARBALL_URL="${REPO_URL}/${RELEASE_TAG}/${TARBALL_NAME}"
CHECKSUM_URL="${BASE_URL}/SHA256SUMS"
DESKTOP_URL="${BASE_URL}/l-tunes.desktop"
ICON_URL="${BASE_URL}/l-tunes.svg"
UNINSTALL_URL="${BASE_URL}/uninstall.sh"
UPDATE_URL="${BASE_URL}/update.sh"

#Rutas de carpetas en donde se van a extraer los archivos
appId=local-tunes
data="${XDG_DATA_HOME:-$HOME/.local/share}"
lib=$HOME/.local/lib/$appId
bin=$HOME/.local/bin
desktop=$data/applications
icon=$data/icons/hicolor/scalable/apps

TARGET_BIN=$lib/local-tunes
TARGET_UNINSTALL=$lib/uninstall.sh
TARGET_UPDATE=$lib/update.sh
TARGET_DESKTOP=$desktop/l-tunes.desktop
TARGET_ICON=$icon/l-tunes.svg
TARGET_CMD=$bin/$appId
INSTALL_RECORD=$lib/install.txt

# Rutas temporal de extracion de archivos y los LOGS
TMP_DIR="$(mktemp -d)"
DEPS_LOG="${TMP_DIR}/deps.log"
SPINNER_PID=""

# Funciones adicionales
cleanup() {
  if [ -n "${SPINNER_PID}" ] && kill -0 "${SPINNER_PID}" 2>/dev/null; then
    kill "${SPINNER_PID}" 2>/dev/null || true
    wait "${SPINNER_PID}" 2>/dev/null || true
  fi
  if [ -t 1 ]; then
    printf "\033[?25h"
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

info() {
  printf "\033[1;36m[Local Tunes]\033[0m %s\n" "$*"
}

warn() {
  printf "\033[1;33m[Aviso]\033[0m %s\n" "$*"
}

err() {
  printf "\033[1;31m[Error]\033[0m %s\n" "$*" >&2
  exit 1
}

draw_bar() {
  local pct="$1"
  local label="$2"
  local width=28
  local filled=$(( pct * width / 100 ))
  local empty=$(( width - filled ))
  local bar_fill=""
  local bar_empty=""

  [ "$filled" -gt 0 ] && bar_fill=$(printf '%*s' "$filled" '' | tr ' ' '━')
  [ "$empty" -gt 0 ] && bar_empty=$(printf '%*s' "$empty" '' | tr ' ' '─')

  if [ -t 1 ]; then
    printf "\r\033[1;36m[Local Tunes]\033[0m \033[1;32m%s\033[0m\033[0;90m%s\033[0m %3d%%  %s\033[K" \
      "$bar_fill" "$bar_empty" "$pct" "$label"
  else
    printf "[Local Tunes] %3d%% - %s\n" "$pct" "$label"
  fi
}

run_with_progress() {
  local start_pct="$1"
  local end_pct="$2"
  local label="$3"
  local log_file="$4"
  shift 4

  : >"$log_file"
  if [ -t 1 ]; then
    printf "\033[?25l"
  fi

  "$@" >"$log_file" 2>&1 &
  local cmd_pid=$!

  local cur="$start_pct"
  local frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
  local i=0

  while kill -0 "$cmd_pid" 2>/dev/null; do
    local frame="${frames[$((i % ${#frames[@]}))]}"
    draw_bar "$cur" "${frame} ${label}"
    if [ "$cur" -lt "$end_pct" ]; then
      cur=$((cur + 1))
    fi
    i=$((i + 1))
    sleep 0.25
  done

  local rc=0
  wait "$cmd_pid" || rc=$?

  if [ "$rc" -ne 0 ]; then
    draw_bar "$cur" "✗ Falló: ${label}"
    printf "\n"
    printf "\033[1;31mÚltimas líneas del registro (%s):\033[0m\n" "$log_file" >&2
    tail -n 25 "$log_file" >&2 || true
    exit "$rc"
  fi

  draw_bar "$end_pct" "✓ ${label}"
  if [ -t 1 ]; then
    printf "\033[?25h"
  fi
  printf "\n"
}

refresh() {
  update-desktop-database -q "$data/applications" 2>/dev/null || true
  gtk-update-icon-cache -q -t "$data/icons/hicolor" 2>/dev/null || true
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || err "Se requiere '$1' para continuar."
}

verify_tarball() {
  local tarball="$1"
  local sums="$2"
  local name="$3"
  local expected actual

  expected="$(awk -v f="$name" -v tag="$RELEASE_TAG" '
    /^[[:space:]]*$/ || /^[[:space:]]*#/ { next }
    NF == 1 {
      section = $1
      gsub(/^\[|\]$/, "", section)
      sub(/:$/, "", section)
      next
    }
    {
      n = $2
      sub(/^\*/, "", n)
      sub(/^\.\//, "", n)
      if (section == "") {
        if (n == f) { print $1; exit }
      } else if (section == tag && n == f) {
        print $1; exit
      }
    }
  ' "$sums")"

  if [ -z "$expected" ]; then
    printf "No se encontró la suma SHA-256 de %s en %s\n" "$name" "$sums" >&2
    return 1
  fi

  actual="$(sha256sum "$tarball" | awk '{print $1}')"
  if [ "$actual" != "$expected" ]; then
    printf "La suma SHA-256 no coincide para %s\n  esperado: %s\n  obtenido: %s\n" \
      "$name" "$expected" "$actual" >&2
    return 1
  fi

  printf "%s  %s\n" "$actual" "$name"
}

prepare_root() {
  if [ "$(id -u)" -eq 0 ]; then
    ROOT_PREFIX=""
    return
  fi
  command -v sudo >/dev/null 2>&1 || err "Se requiere 'sudo' o ejecutar como root para instalar dependencias del sistema."
  # Valida credenciales antes de dibujar la barra para no encimar prompts
  if ! sudo -n true 2>/dev/null; then
    info "Se necesita permiso de administrador para dependencias del sistema..."
    sudo -v < /dev/tty 2>/dev/null || sudo -v
  fi
  ROOT_PREFIX="sudo"
}

run_root() {
  if [ -z "${ROOT_PREFIX:-}" ]; then
    "$@"
  else
    "$ROOT_PREFIX" "$@"
  fi
}

# Funcion que instala las depencias segun la distro de GNU/linux
install_system_deps() {
  if [ ! -r /etc/os-release ]; then
    draw_bar 25 "⚠ Sin /etc/os-release; omitiendo deps"
    printf "\n"
    return
  fi

  # shellcheck disable=SC1091
  . /etc/os-release

  local id_like="${ID_LIKE:-}"
  local distro_id="${ID:-}"
  local family=""

  case "$distro_id $id_like" in
    *debian*|*ubuntu*|*mint*) family="debian" ;;
    *fedora*|*rhel*|*centos*|*rocky*|*alma*) family="fedora" ;;
    *arch*|*cachyos*|*manjaro*|*endeavouros*) family="arch" ;;
    *opensuse*|*suse*) family="suse" ;;
  esac

  local pkgs=()
  local missing=()

  case "$family" in
    debian)
      pkgs=(libwebkit2gtk-4.1-0 gstreamer1.0-plugins-base gstreamer1.0-plugins-good gstreamer1.0-libav xdg-utils libglib2.0-bin)
      for pkg in "${pkgs[@]}"; do
        dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q "install ok installed" || missing+=("$pkg")
      done
      if [ "${#missing[@]}" -eq 0 ]; then
        draw_bar 30 "✓ Dependencias del sistema listas"
        printf "\n"
        return
      fi
      prepare_root
      run_with_progress 5 18 "Actualizando índices (apt)" "$DEPS_LOG" run_root apt-get update -y
      run_with_progress 18 35 "Instalando dependencias (${#missing[@]} paquetes)" "$DEPS_LOG" run_root apt-get install -y "${missing[@]}"
      ;;
    fedora)
      pkgs=(webkit2gtk4.1 gstreamer1-plugins-base gstreamer1-plugins-good gstreamer1-libav xdg-utils glib2)
      for pkg in "${pkgs[@]}"; do
        rpm -q "$pkg" >/dev/null 2>&1 || missing+=("$pkg")
      done
      if [ "${#missing[@]}" -eq 0 ]; then
        draw_bar 30 "✓ Dependencias del sistema listas"
        printf "\n"
        return
      fi
      prepare_root
      run_with_progress 5 35 "Instalando dependencias (dnf)" "$DEPS_LOG" run_root dnf install -y "${missing[@]}"
      ;;
    arch)
      pkgs=(webkit2gtk-4.1 gst-plugins-base gst-plugins-good gst-libav xdg-utils glib2)
      for pkg in "${pkgs[@]}"; do
        pacman -Qi "$pkg" >/dev/null 2>&1 || missing+=("$pkg")
      done
      if [ "${#missing[@]}" -eq 0 ]; then
        draw_bar 30 "✓ Dependencias del sistema listas"
        printf "\n"
        return
      fi
      prepare_root
      run_with_progress 5 35 "Instalando dependencias (pacman)" "$DEPS_LOG" run_root pacman -Syu --needed --noconfirm "${missing[@]}"
      ;;
    suse)
      pkgs=(libwebkit2gtk-4_1-0 gstreamer-plugins-base gstreamer-plugins-good gstreamer-plugins-libav xdg-utils glib2-tools)
      for pkg in "${pkgs[@]}"; do
        rpm -q "$pkg" >/dev/null 2>&1 || missing+=("$pkg")
      done
      if [ "${#missing[@]}" -eq 0 ]; then
        draw_bar 30 "✓ Dependencias del sistema listas"
        printf "\n"
        return
      fi
      prepare_root
      run_with_progress 5 35 "Instalando dependencias (zypper)" "$DEPS_LOG" run_root zypper --non-interactive install "${missing[@]}"
      ;;
    *)
      draw_bar 30 "⚠ Distro no mapeada; omitiendo deps"
      printf "\n"
      ;;
  esac
}

# Proceso de instalacion y extracion de los archivos
need_cmd curl
need_cmd tar
need_cmd sha256sum
need_cmd awk

draw_bar 2 "Verificando entorno (${PKG_ARCH})"
printf "\n"

install_system_deps

mkdir -p "$lib" "$bin" "$desktop" "$icon"

run_with_progress 35 60 "Descargando LocalTunes-${PKG_ARCH}.tar.gz" "${TMP_DIR}/dl.log" \
  bash -c 'set -euo pipefail; curl -fsSL "$1" -o "$2"; curl -fsSL "$3" -o "$4"' \
  _ "$TARBALL_URL" "${TMP_DIR}/${TARBALL_NAME}" "$CHECKSUM_URL" "${TMP_DIR}/SHA256SUMS"

run_with_progress 60 68 "Verificando integridad (SHA-256)" "${TMP_DIR}/sha.log" \
  verify_tarball "${TMP_DIR}/${TARBALL_NAME}" "${TMP_DIR}/SHA256SUMS" "$TARBALL_NAME"

run_with_progress 68 82 "Limpiando y extrayendo en ~/.local/lib/local-tunes" "${TMP_DIR}/extract.log" \
  bash -c 'set -euo pipefail; rm -rf "${1:?}"/*; tar -xzf "$2" -C "$1" --strip-components=1; chmod +x "$3"' \
  _ "$lib" "${TMP_DIR}/${TARBALL_NAME}" "$TARGET_BIN"

run_with_progress 82 95 "Configurando lanzador, ícono, actualizador y desinstalador" "${TMP_DIR}/desktop.log" \
  bash -c '
    set -euo pipefail
    curl -fsSL "$1" -o "$2" && chmod +x "$2"
    curl -fsSL "$3" -o "$4" && chmod +x "$4"
    curl -fsSL "$5" -o "$6"
    curl -fsSL "$7" -o "$8"
    sed -i -e "s|^Exec=.*|Exec=$9 %U|" -e "s|^Icon=.*|Icon=l-tunes|" "$8"
    mv -f "$8" "${10}" && chmod 644 "${10}"
  ' _ \
  "$UNINSTALL_URL" "$TARGET_UNINSTALL" \
  "$UPDATE_URL" "$TARGET_UPDATE" \
  "$ICON_URL" "$TARGET_ICON" \
  "$DESKTOP_URL" "${TMP_DIR}/l-tunes.desktop" "$TARGET_BIN" "$TARGET_DESKTOP"

rm -f "$TARGET_CMD"
cat >"$TARGET_CMD" <<EOF
#!/usr/bin/env bash
set -euo pipefail

case "\${1:-}" in
  --version|-v)
    printf "%s\n" "${RELEASE_TAG}"
    ;;
  --uninstall)
    exec "${TARGET_UNINSTALL}"
    ;;
  --update|-u)
    shift
    exec "${TARGET_UPDATE}" "\$@"
    ;;
esac

exit 0
EOF
chmod +x "$TARGET_CMD"
refresh

cat >"$INSTALL_RECORD" <<EOF
app=$appId
version=$RELEASE_TAG
arch=$PKG_ARCH
installed_at=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
binary=$TARGET_BIN
desktop=$TARGET_DESKTOP
icon=$TARGET_ICON
cmd=$TARGET_CMD
uninstall=$TARGET_UNINSTALL
update=$TARGET_UPDATE
EOF

draw_bar 100 "Listo: Local Tunes ${RELEASE_TAG}"
printf "\n"
info "Instalado en ${lib}"
info "Versión: ${appId} --version | Actualizar: ${appId} --update [versión] | Desinstalar: ${appId} --uninstall"
case ":$PATH:" in
  *":${bin}:"*) ;;
  *) warn "Agrega ${bin} a tu PATH para usar '${appId}' desde la terminal." ;;
esac