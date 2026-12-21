#!/usr/bin/env bash
# Rebuild the private wl-clip-persist variant for clipboard-persist.service.
# Only the latest ordinary regular selection is retained, in memory, per seat.
set -euo pipefail
here=$(dirname "$(realpath "$0")")
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
curl -fsSL https://codeload.github.com/Linus789/wl-clip-persist/tar.gz/refs/tags/v0.5.0 -o source.tar.gz
echo 'fdd2506e6556dda943a164d891fe498985838fdd0e94c54e595a8f1cd8c49b66  source.tar.gz' | sha256sum -c -
bsdtar -xf source.tar.gz
cd wl-clip-persist-0.5.0
patch -p1 < "$here/clipboard-retain.patch"
cargo build --release --locked
install -Dm755 target/release/wl-clip-persist "$HOME/.local/bin/wl-clip-retain"
