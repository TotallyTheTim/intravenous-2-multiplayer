#!/usr/bin/env bash
# Copies the mod into the game's local-mods folder (the official location; nothing in the game is changed).
# Remove the mod again with: ./deploy.sh --remove
set -euo pipefail
GAME="/c/Program Files (x86)/Steam/steamapps/common/Intravenous 2"
DEST="$GAME/mods/coop"
cd "$(dirname "$0")"
if [[ "${1:-}" == "--remove" ]]; then rm -rf -- "$DEST"; echo "removed $DEST"; exit 0; fi
python check.py >/dev/null || { python check.py; exit 1; }
mkdir -p "$DEST"
rm -rf -- "$DEST/files"
cp -r files "$DEST/files"
cp metadata "$DEST/metadata"
echo "deployed to $DEST"
