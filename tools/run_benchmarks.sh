#!/usr/bin/env bash
# Runs every measurement used in the paper and writes CSVs to results/.
#
#   tools/run_benchmarks.sh [reps]
set -euo pipefail
cd "$(dirname "$0")/.."

REPS="${1:-100}"
OUT="${OUT:-$PWD/results}"
GODOT="${GODOT:-godot}"
PORT=8090
DB="$(mktemp -d)/bench.db"
mkdir -p "$OUT"

echo "== server: storage at rest and key derivation"
(cd server && python3 bench_server.py --out "$OUT" --reps "$REPS")

echo "== starting benchmark key server"
for n in 4 25 100 365 1000; do
    for scheme in chain independent; do
        python3 server/keyserver.py --db "$DB" create "bench-$scheme-$n" \
            --scheme "$scheme" --releases "$n" --period 86400 --start 0 >/dev/null
    done
done
python3 server/keyserver.py --db "$DB" serve --port "$PORT" --allow-time-override --quiet &
SERVER_PID=$!
trap 'kill $SERVER_PID 2>/dev/null; rm -rf "$(dirname "$DB")"' EXIT
sleep 1

echo "== client: derivation, AES, storage, bundle, transit"
GODOT_MCP_RUNTIME=0 "$GODOT" --headless --path game --script res://bench/bench_client.gd -- \
    --out "$OUT" --server "http://127.0.0.1:$PORT" --reps "$REPS" 2>&1 | grep -vE '^\s*$|MCPRuntimeServer'
