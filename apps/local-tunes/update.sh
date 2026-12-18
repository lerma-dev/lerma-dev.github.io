#!/usr/bin/env bash
set -euo pipefail

BASE_URL="https://lerma-dev.github.io/apps/local-tunes"
REPO_URL="https://github.com/lerma-dev/local-tunes-desktop/releases/download"
RELEASES_API="https://api.github.com/repos/lerma-dev/local-tunes-desktop/releases"
FALLBACK_RELEASE_TAG="linux-v1.0.2"

# Verificar arquitectura del sistema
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

# Rutas de archivos a descargar
CHECKSUM_URL="${BASE_URL}/SHA256SUMS"
DESKTOP_URL="${BASE_URL}/l-tunes.desktop"
ICON_URL="${BASE_URL}/l-tunes.svg"
UNINSTALL_URL="${BASE_URL}/uninstall.sh"
UPDATE_URL="${BASE_URL}/update.sh"

# Rutas de instalación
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

TMP_DIR="$(mktemp -d)"

cleanup() {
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

usage() {
  cat <<'EOF'
Uso:
  local-tunes --update [versión]
  local-tunes --update --list

Sin versión instala la última release de Linux disponible.
Ejemplos:
  local-tunes --update
  local-tunes --update linux-v1.0.2
  local-tunes --update 1.0.2
  local-tunes --update --list
EOF
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || err "Se requiere '$1' para continuar."
}

normalize_tag() {
  case "$1" in
    linux-v*) printf '%s\n' "$1" ;;
    v*) printf 'linux-%s\n' "$1" ;;
    *) printf 'linux-v%s\n' "$1" ;;
  esac
}

list_linux_releases() {
  curl -fsSL -H "Accept: application/vnd.github+json" "${RELEASES_API}?per_page=100" 2>/dev/null \
    | grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"linux-v[^"]+"' \
    | sed -E 's/.*"(linux-v[^"]+)"/\1/' || true
}

checksum_from_file() {
  local sums="$1"
  local name="$2"

  awk -v f="$name" -v tag="$RELEASE_TAG" '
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
  ' "$sums"
}

digest_from_release_json() {
  local json="$1"
  local name="$2"

  awk -v f="$name" '
    /^[[:space:]]*"name":/ {
      line = $0
      sub(/^[[:space:]]*"name":[[:space:]]*"/, "", line)
      sub(/".*$/, "", line)
      in_asset = (line == f)
      next
    }
    in_asset && /^[[:space:]]*"digest":/ {
      line = $0
      sub(/^.*"sha256:/, "", line)
      sub(/".*$/, "", line)
      if (line ~ /^[0-9a-f]+$/) { print line; exit }
    }
  ' "$json"
}

refresh() {
  update-desktop-database -q "$data/applications" 2>/dev/null || true
  gtk-update-icon-cache -q -t "$data/icons/hicolor" 2>/dev/null || true
}

need_cmd curl
need_cmd tar
need_cmd sha256sum
need_cmd awk

REQUESTED_TAG=""
LIST_ONLY=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --list|-l)
      LIST_ONLY=1
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      err "Opción desconocida: $1"
      ;;
    *)
      if [ -n "$REQUESTED_TAG" ]; then
        err "Solo se puede indicar una versión."
      fi
      REQUESTED_TAG="$1"
      ;;
  esac
  shift
done

AVAILABLE="$(list_linux_releases)"

if [ "$LIST_ONLY" -eq 1 ]; then
  if [ -z "$AVAILABLE" ]; then
    err "No se pudieron consultar las versiones disponibles en GitHub."
  fi
  info "Versiones disponibles:"
  printf '%s\n' "$AVAILABLE" | sed 's/^/  - /'
  exit 0
fi

if [ -n "$REQUESTED_TAG" ]; then
  RELEASE_TAG="$(normalize_tag "$REQUESTED_TAG")"
  if ! printf '%s\n' "$RELEASE_TAG" | grep -Eq '^linux-v[0-9]+\.[0-9]+\.[0-9]+([-.+][A-Za-z0-9.-]+)?$'; then
    err "Versión inválida: ${REQUESTED_TAG} (ejemplo: linux-v1.0.1 o 1.0.1)."
  fi
  if [ -n "$AVAILABLE" ] && ! printf '%s\n' "$AVAILABLE" | grep -Fxq "$RELEASE_TAG"; then
    printf "\033[1;33m[Aviso]\033[0m La versión %s no aparece en la lista de releases.\n" "$RELEASE_TAG" >&2
    info "Versiones disponibles:"
    printf '%s\n' "$AVAILABLE" | sed 's/^/  - /'
    err "Elige una versión disponible."
  fi
else
  if [ -z "$AVAILABLE" ]; then
    warn "No se pudo consultar GitHub; usando versión conocida ${FALLBACK_RELEASE_TAG}."
    RELEASE_TAG="$FALLBACK_RELEASE_TAG"
  else
    info "Versiones disponibles:"
    printf '%s\n' "$AVAILABLE" | sed 's/^/  - /'
    RELEASE_TAG="$(printf '%s\n' "$AVAILABLE" | head -n 1)"
    info "Usando la última versión: ${RELEASE_TAG}"
  fi
fi

TARBALL_NAME="LocalTunes-${PKG_ARCH}.tar.gz"
TARBALL_URL="${REPO_URL}/${RELEASE_TAG}/${TARBALL_NAME}"
RELEASE_JSON_URL="${RELEASES_API}/tags/${RELEASE_TAG}"

info "Actualizando Local Tunes a ${RELEASE_TAG} (${PKG_ARCH})..."

# Descargar y preparar todo antes de tocar la instalación actual
curl -fsSL "$TARBALL_URL" -o "${TMP_DIR}/${TARBALL_NAME}"
curl -fsSL "$UNINSTALL_URL" -o "${TMP_DIR}/uninstall.sh"
curl -fsSL "$UPDATE_URL" -o "${TMP_DIR}/update.sh"
curl -fsSL "$DESKTOP_URL" -o "${TMP_DIR}/l-tunes.desktop"
curl -fsSL "$ICON_URL" -o "${TMP_DIR}/l-tunes.svg"
curl -fsSL "$CHECKSUM_URL" -o "${TMP_DIR}/SHA256SUMS" 2>/dev/null || true
curl -fsSL -H "Accept: application/vnd.github+json" "$RELEASE_JSON_URL" -o "${TMP_DIR}/release.json" 2>/dev/null || true

info "Verificando integridad (SHA-256)..."
EXPECTED_HASH=""
if [ -s "${TMP_DIR}/release.json" ]; then
  EXPECTED_HASH="$(digest_from_release_json "${TMP_DIR}/release.json" "$TARBALL_NAME" || true)"
fi
if [ -z "$EXPECTED_HASH" ]; then
  warn "No se pudo obtener el digest de GitHub; usando ${CHECKSUM_URL}."
  if [ -s "${TMP_DIR}/SHA256SUMS" ]; then
    EXPECTED_HASH="$(checksum_from_file "${TMP_DIR}/SHA256SUMS" "$TARBALL_NAME" || true)"
  fi
fi
[ -n "$EXPECTED_HASH" ] || err "No se pudo obtener la suma SHA-256 de ${TARBALL_NAME} para ${RELEASE_TAG}."
ACTUAL_HASH="$(sha256sum "${TMP_DIR}/${TARBALL_NAME}" | awk '{print $1}')"
if [ "$ACTUAL_HASH" != "$EXPECTED_HASH" ]; then
  err "La suma SHA-256 no coincide para ${TARBALL_NAME} (esperado: ${EXPECTED_HASH}, obtenido: ${ACTUAL_HASH})."
fi

info "Preparando nueva versión..."
mkdir -p "${TMP_DIR}/newlib"
tar -xzf "${TMP_DIR}/${TARBALL_NAME}" -C "${TMP_DIR}/newlib" --strip-components=1
chmod +x "${TMP_DIR}/newlib/local-tunes"
cp "${TMP_DIR}/uninstall.sh" "${TMP_DIR}/newlib/uninstall.sh"
cp "${TMP_DIR}/update.sh" "${TMP_DIR}/newlib/update.sh"
chmod +x "${TMP_DIR}/newlib/uninstall.sh" "${TMP_DIR}/newlib/update.sh"

# Reemplazar por completo el contenido de ~/.local/lib/local-tunes
info "Eliminando versión anterior y colocando la nueva en ${lib}..."
mkdir -p "$HOME/.local/lib" "$bin" "$desktop" "$icon"
rm -rf "$lib"
mv "${TMP_DIR}/newlib" "$lib"

sed -i -e "s|^Exec=.*|Exec=${TARGET_BIN} %U|" -e "s|^Icon=.*|Icon=l-tunes|" "${TMP_DIR}/l-tunes.desktop"
cp "${TMP_DIR}/l-tunes.desktop" "$TARGET_DESKTOP"
chmod 644 "$TARGET_DESKTOP"
cp "${TMP_DIR}/l-tunes.svg" "$TARGET_ICON"
chmod 644 "$TARGET_ICON"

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

refresh

info "Listo: Local Tunes actualizado a ${RELEASE_TAG}"
info "Tus datos de usuario en ${data}/${appId} no se modificaron."
