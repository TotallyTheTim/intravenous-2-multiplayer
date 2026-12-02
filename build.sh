#!/usr/bin/env bash
# Builds both zips: coop/dist/IV2-Coop-<ver>.zip and pvp/dist/IV2-PVP-<ver>.zip (syntax check first).
# Refuses a version that already has a zip: bump VERSION (and the workshop_bug_thread line) before each build.
# --force rebuilds anyway.
set -euo pipefail
cd "$(dirname "$0")"
python strip.py  # files/ is generated from src/ (one source for IV2 + IV3)
coop_v=$(sed -n 's/.*VERSION = "\([^"]*\)".*/\1/p' coop/files/main.lua | head -1)
pvp_v=$(sed -n 's/^local VERSION = "\([^"]*\)".*/\1/p' pvp/files/main.lua | head -1)
if [[ "${1:-}" != "--force" ]]; then
	for z in "coop/dist/IV2-Coop-$coop_v.zip" "pvp/dist/IV2-PVP-$pvp_v.zip"; do
		[[ -e "$z" ]] && { echo "$z already exists: bump the version (or --force)"; exit 1; }
	done
fi
(cd coop && python check.py >/dev/null || { python check.py | grep -v '^ok'; exit 1; })
(cd pvp && python ../coop/check.py >/dev/null || { python ../coop/check.py | grep -v '^ok'; exit 1; })
(cd coop && python package.py)
(cd pvp && python package.py)
