#!/usr/bin/env bash
# Download the Zenzai weight bundled into Core and verify it against a pinned SHA-256.
#
# The model is not committed to git. Run this once before `swift build` / `swift test`
# (and before building the GUI app in Xcode). The download is pinned to a Hugging Face
# commit and checked against the hash below; a mismatch aborts and deletes the file.
#
# Usage: scripts/fetch-model.sh [small|xsmall]   (default: small)
#   small  -> Core/Sources/Core/zenz-v3.gguf  (bundled; what the server uses by default)
#   xsmall -> .build/models/zenz-v3.2-xsmall.gguf (for benchmarks via --zenz-weight)

set -euo pipefail
cd "$(dirname "$0")/.."

variant="${1:-small}"
case "$variant" in
  small)
    repo="Miwa-Keita/zenz-v3.2-small-gguf"
    rev="ef3e66e3665fe6a19598e6578e9b88a994b647fd"
    sha256="29c223d4c23327b80fd13ebb5ab2555057a46317997d5da391584ffbef0db673"
    dest="Core/Sources/Core/zenz-v3.gguf"
    ;;
  xsmall)
    repo="Miwa-Keita/zenz-v3.2-xsmall-gguf"
    rev="42cab8392a3727d1cf80932cf2275b7d523fbb9f"
    sha256="00c64b3d318045a708d0cad5434faccab10f5481a49e6362864551fd0995fa58"
    dest=".build/models/zenz-v3.2-xsmall.gguf"
    ;;
  *)
    echo "usage: $0 [small|xsmall]" >&2
    exit 2
    ;;
esac

file="ggml-model-Q5_K_M.gguf"
url="https://huggingface.co/${repo}/resolve/${rev}/${file}"

verify() {
  echo "${sha256}  $1" | shasum -a 256 -c --status
}

if [ -f "$dest" ] && verify "$dest"; then
  echo "ok: $dest already present and verified"
  exit 0
fi

mkdir -p "$(dirname "$dest")"
tmp="$(mktemp "${dest}.XXXXXX")"
trap 'rm -f "$tmp"' EXIT
echo "downloading $url"
curl --fail --location --proto '=https' --tlsv1.2 -o "$tmp" "$url"
if ! verify "$tmp"; then
  echo "error: SHA-256 mismatch for $url (expected $sha256)" >&2
  exit 1
fi
mv "$tmp" "$dest"
trap - EXIT
echo "ok: $dest"
