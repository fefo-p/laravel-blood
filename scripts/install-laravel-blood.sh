#!/bin/sh
# Installs the laravel-blood installer binary from GitHub Releases.
# Env overrides:
#   LARAVEL_BLOOD_VERSION  release version/tag (e.g. 0.20.5 or v0.20.5); default: latest
#   INSTALL_DIR            installation directory (default: $HOME/.local/bin)
#   LARAVEL_BLOOD_REPO_SLUG  GitHub owner/repo (default: fefo-p/laravel-blood)
set -eu

REPO_SLUG="${LARAVEL_BLOOD_REPO_SLUG:-fefo-p/laravel-blood}"
VERSION="${LARAVEL_BLOOD_VERSION:-}"
INSTALL_DIR="${INSTALL_DIR:-$HOME/.local/bin}"

fail() {
    printf 'laravel-blood installer: %s\n' "$1" >&2
    exit 1
}

os="$(uname -s)"
case "$os" in
    Darwin) os_part="darwin" ;;
    Linux) os_part="linux" ;;
    *) fail "unsupported operating system: $os (macOS and Linux are supported)" ;;
esac

arch="$(uname -m)"
case "$arch" in
    x86_64|amd64) arch_part="x86_64" ;;
    arm64|aarch64) arch_part="aarch64" ;;
    *) fail "unsupported architecture: $arch (x86_64 and arm64/aarch64 are supported)" ;;
esac

asset="laravel-blood-${os_part}-${arch_part}"

if [ -n "$VERSION" ]; then
    VERSION="${VERSION#v}"
    release_base="https://github.com/${REPO_SLUG}/releases/download/v${VERSION}"
else
    release_base="https://github.com/${REPO_SLUG}/releases/latest/download"
fi

tmpdir="$(mktemp -d 2>/dev/null || mktemp -d -t laravel-blood)"
trap 'rm -rf "$tmpdir"' EXIT INT TERM

download() {
    url="$1"
    out="$2"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --retry 3 -o "$out" "$url"
    elif command -v wget >/dev/null 2>&1; then
        wget -q -O "$out" "$url"
    else
        fail "curl or wget is required to download $url"
    fi
}

download "${release_base}/${asset}" "${tmpdir}/${asset}" || fail "could not download ${release_base}/${asset}"
download "${release_base}/SHASUMS256.txt" "${tmpdir}/SHASUMS256.txt" || fail "could not download ${release_base}/SHASUMS256.txt"

expected="$(awk -v name="$asset" '$2 == name || $2 == "*" name { print $1; exit }' "${tmpdir}/SHASUMS256.txt")"
[ -n "$expected" ] || fail "no checksum for ${asset} in SHASUMS256.txt"

if command -v sha256sum >/dev/null 2>&1; then
    actual="$(sha256sum "${tmpdir}/${asset}" | awk '{ print $1 }')"
elif command -v shasum >/dev/null 2>&1; then
    actual="$(shasum -a 256 "${tmpdir}/${asset}" | awk '{ print $1 }')"
else
    fail "sha256sum or shasum is required to verify the download"
fi

[ "$actual" = "$expected" ] || fail "checksum mismatch for ${asset}: expected ${expected}, got ${actual}"

mkdir -p "$INSTALL_DIR" || fail "could not create $INSTALL_DIR"
installed="${INSTALL_DIR}/laravel-blood"
cp "${tmpdir}/${asset}" "$installed"
chmod 0755 "$installed"

printf 'installed %s to %s\n' "$asset" "$installed"
"$installed" -v || true

case ":${PATH}:" in
    *":${INSTALL_DIR}:"*) ;;
    *)
        printf '\nAdd %s to your PATH before running laravel-blood:\n' "$INSTALL_DIR"
        printf '  export PATH="%s:$PATH"\n' "$INSTALL_DIR"
        ;;
esac
