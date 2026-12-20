#!/usr/bin/env bash
# Creates the demo key calendars and encrypted content bundles.
#
#   tools/setup_demo.sh [period_seconds]
#
# Afterwards start the key server with:
#   python3 server/keyserver.py --db server/demo.db serve --allow-time-override
set -euo pipefail
cd "$(dirname "$0")/.."

PERIOD="${1:-86400}"
DB=server/demo.db
GODOT="${GODOT:-godot}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

rm -f "$DB"
START=$(date +%s)
N=$(python3 -c 'import json;print(len(json.load(open("game/source_assets/manifest.json"))))')

for scheme in chain independent; do
    python3 server/keyserver.py --db "$DB" create "demo-$scheme" \
        --scheme "$scheme" --releases "$N" --period "$PERIOD" --start "$START"
    python3 server/keyserver.py --db "$DB" export "demo-$scheme" "$TMP/$scheme.keys"
    GODOT_MCP_RUNTIME=0 "$GODOT" --headless --path game --script res://tools/build_bundle.gd -- \
        --keys "$TMP/$scheme.keys" --scheme "$scheme" --out "res://content/demo_$scheme.hcb" \
        2>&1 | grep -E 'wrote|rror'
done
echo "start time: $START, period: ${PERIOD}s"
