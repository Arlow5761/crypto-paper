#!/usr/bin/env python3
"""Server-side measurements for the paper.

1. Storage at rest: for every N and scheme, a fresh SQLite database holding a
   single calendar. Records the key material bytes (sum of BLOB lengths) and
   the database file size (page_count * page_size).
2. Key derivation: time for the server to compute K_d = H^(N-d)(seed) without
   the cache, for every d in 1..N, plus the cost of a cached lookup.

Usage: python bench_server.py --out ../results [--reps 100]
"""

from __future__ import annotations

import argparse
import csv
import platform
import statistics
import tempfile
import time
from pathlib import Path

import keyserver as ks

NS = (4, 25, 100, 365, 1000)


def storage_at_rest(out: Path) -> None:
    rows = []
    with tempfile.TemporaryDirectory() as tmp:
        for n in NS:
            for scheme in ks.SCHEMES:
                path = Path(tmp) / f"{scheme}_{n}.db"
                conn = ks.connect(path)
                ks.create_calendar(conn, "bench", scheme, n, 0, 86400)
                conn.execute("VACUUM")
                key_bytes = conn.execute(
                    "SELECT COALESCE((SELECT SUM(length(seed)) FROM calendar), 0) + "
                    "COALESCE((SELECT SUM(length(key)) FROM release_key), 0)"
                ).fetchone()[0]
                pages = conn.execute("PRAGMA page_count").fetchone()[0]
                page_size = conn.execute("PRAGMA page_size").fetchone()[0]
                conn.close()
                rows.append({
                    "n": n, "scheme": scheme, "key_bytes": key_bytes,
                    "pages": pages, "page_size": page_size,
                    "db_bytes": pages * page_size, "file_bytes": path.stat().st_size,
                })
    write_csv(out / "server_storage.csv", rows)


def derivation(out: Path, n: int, reps: int) -> None:
    seed = ks.secrets.token_bytes(ks.KEY_SIZE)
    # warm-up
    for d in range(1, n + 1):
        ks.chain_key(seed, n, d)
    rows = []
    for d in range(1, n + 1):
        samples = []
        for _ in range(reps):
            t0 = time.perf_counter_ns()
            ks.chain_key(seed, n, d)
            samples.append(time.perf_counter_ns() - t0)
        rows.append(summary({"d": d, "hashes": n - d}, samples))
    write_csv(out / "server_derivation.csv", rows)

    # A cached lookup, i.e. every request after the first one of a release.
    rel = ks.KeyRelease(conn=None, cache=True)
    rel._chain(seed, n, 1)
    samples = []
    for _ in range(reps * 10):
        t0 = time.perf_counter_ns()
        rel._chain(seed, n, 1)
        samples.append(time.perf_counter_ns() - t0)
    write_csv(out / "server_cached.csv", [summary({"n": n}, samples)])


def summary(base: dict, samples_ns: list[int]) -> dict:
    s = sorted(samples_ns)
    base.update(
        median_us=statistics.median(s) / 1000,
        p95_us=s[int(0.95 * (len(s) - 1))] / 1000,
        min_us=s[0] / 1000,
    )
    return base


def write_csv(path: Path, rows: list[dict]) -> None:
    with path.open("w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0]))
        w.writeheader()
        w.writerows(rows)
    print(f"wrote {path} ({len(rows)} rows)")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="../results")
    ap.add_argument("--reps", type=int, default=100)
    ap.add_argument("--n", type=int, default=1000)
    args = ap.parse_args()
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    (out / "server_env.txt").write_text(
        f"python {platform.python_version()}\nsqlite {ks.sqlite3.sqlite_version}\n"
        f"{platform.platform()}\n{platform.processor()}\n"
    )
    storage_at_rest(out)
    derivation(out, args.n, args.reps)


if __name__ == "__main__":
    main()
