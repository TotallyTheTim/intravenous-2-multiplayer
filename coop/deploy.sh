#!/usr/bin/env bash
# Copies the mod into the game's local-mods folder (the official location; nothing in the game is changed).
# Remove the mod again with: ./deploy.sh --remove
set -euo pipefail
GAME="/c/Program Files (x86)/Steam/steamapps/common/Intravenous 2"
DEST="$GAME/mods/coop"
cd "$(dirname "$0")"
python ../strip.py >/dev/null  # files/ is generated from src/
if [[ "${1:-}" == "--remove" ]]; then rm -rf -- "$DEST"; echo "removed $DEST"; exit 0; fi
python check.py >/dev/null || { python check.py; exit 1; }
mkdir -p "$DEST"
# Everything but files/agent/: the harness's command files live there while the games run (hot reload).
mkdir -p "$DEST/files"
find "$DEST/files" -mindepth 1 -maxdepth 1 ! -name agent -exec rm -rf -- {} +
cp -r files/. "$DEST/files/"
cp metadata "$DEST/metadata"
echo "deployed to $DEST"
