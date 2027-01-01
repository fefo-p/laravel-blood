#!/usr/bin/env bash
# Builds release artifacts into dist/ for this repository's current VERSION.
# Usage: scripts/build-release.sh [target-triple]
set -euo pipefail

cd "$(dirname "$0")/.."

VERSION="$(sed -n 's/^pub const VERSION: str = "\(.*\)"/\1/p' cli/src/main.blood)"
if [ -z "$VERSION" ]; then
    echo "could not determine VERSION from cli/src/main.blood" >&2
    exit 1
fi

blood_bin="${BLOOD:-blood}"
if ! command -v "$blood_bin" >/dev/null 2>&1; then
    echo "blood not found on PATH (try export PATH=\"\$HOME/.blood/bin:\$PATH\")" >&2
    exit 1
fi

target="${1:-${TARGET:-}}"
if [ -n "$target" ]; then
    case "$target" in
        *linux*x86_64*|*x86_64*linux*) os_part="linux"; arch_part="x86_64" ;;
        *linux*aarch64*|*aarch64*linux*) os_part="linux"; arch_part="aarch64" ;;
        *darwin*x86_64*|*x86_64*darwin*) os_part="darwin"; arch_part="x86_64" ;;
        *darwin*aarch64*|*aarch64*darwin*) os_part="darwin"; arch_part="aarch64" ;;
        *) echo "unsupported target triple: $target" >&2; exit 1 ;;
    esac
else
    case "$(uname -s)" in
        Darwin) os_part="darwin" ;;
        Linux) os_part="linux" ;;
        *) echo "unsupported host OS: $(uname -s)" >&2; exit 1 ;;
    esac
    case "$(uname -m)" in
        x86_64|amd64) arch_part="x86_64" ;;
        arm64|aarch64) arch_part="aarch64" ;;
        *) echo "unsupported host architecture: $(uname -m)" >&2; exit 1 ;;
    esac
fi

asset="laravel-blood-${os_part}-${arch_part}"
payload="laravel-bloodline-v${VERSION}.tar.gz"
mkdir -p dist

build_args=(build cli.main --release -o "dist/${asset}")
if [ -n "$target" ]; then
    build_args+=(--target "$target")
fi
"$blood_bin" "${build_args[@]}"
chmod 0755 "dist/${asset}"

tar -czf "dist/${payload}" framework packages skeleton docs package.lock

sha256_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{ print $1 }'
    else
        shasum -a 256 "$1" | awk '{ print $1 }'
    fi
}

(
    cd dist
    : > SHASUMS256.txt
    for file in laravel-blood-* "${payload}"; do
        [ -f "$file" ] || continue
        printf '%s  %s\n' "$(sha256_file "$file")" "$file" >> SHASUMS256.txt
    done
    sort -k2 SHASUMS256.txt -o SHASUMS256.txt
)

echo "release artifacts in dist/:"
ls -lh dist
echo
cat dist/SHASUMS256.txt
