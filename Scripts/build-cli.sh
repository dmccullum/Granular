#!/bin/zsh
# Builds granular-cli into dist/cli, with the resource bundle it loads its
# Metal kernels and color stocks from, and links it as ~/.local/bin/granular-cli.
set -euo pipefail

ROOT="${0:A:h:h}"
OUT="$ROOT/dist/cli"

cd "$ROOT"
swift build -c release --product granular-cli

rm -rf "$OUT"
mkdir -p "$OUT"
cp "$ROOT/.build/release/granular-cli" "$OUT/"
cp -R "$ROOT/.build/release/Granular_GranularCore.bundle" "$OUT/"

mkdir -p "$HOME/.local/bin"
ln -sf "$OUT/granular-cli" "$HOME/.local/bin/granular-cli"

echo "Built $OUT/granular-cli"
echo "Linked $HOME/.local/bin/granular-cli"
