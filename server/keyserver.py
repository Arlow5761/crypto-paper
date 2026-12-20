#!/usr/bin/env python3
"""Key release server for periodically released, pre-distributed game content.

Two key schemes are supported so that they can be compared:

* ``chain``       -- reverse SHA-256 hash chain. Only the seed K_N is stored.
                     K_{d-1} = SHA-256(K_d). Releasing day d sends only K_d.
* ``independent`` -- N independent random keys, one row per release.
                     Releasing days h+1..d sends every missing key.

Only the Python standard library is used.

Usage:
    python keyserver.py --db keys.db create NAME --scheme chain --releases 4 --period 60
    python keyserver.py --db keys.db export NAME keys.bin
    python keyserver.py --db keys.db serve --port 8080 [--allow-time-override]

HTTP API:
    GET /calendars/NAME           -> JSON metadata (scheme, releases, start, period, now, current)
    GET /calendars/NAME/keys?have=H[&at=UNIX]
        -> application/octet-stream:
           u32 big-endian current release d, followed by
           chain:       K_d                    (32 bytes, omitted if d <= H)
           independent: K_{H+1} || ... || K_d  (32 bytes each)
"""

from __future__ import annotations

import argparse
import hashlib
import json
import secrets
import sqlite3
import struct
import sys
import time
from functools import lru_cache
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

KEY_SIZE = 32  # AES-256 key == SHA-256 digest
SCHEMES = ("chain", "independent")
SCHEMA = Path(__file__).with_name("schema.sql")


# --------------------------------------------------------------------------- #
# Key derivation
# --------------------------------------------------------------------------- #

def sha256(data: bytes) -> bytes:
    return hashlib.sha256(data).digest()


def chain_key(seed: bytes, releases: int, day: int) -> bytes:
    """K_day = H^(releases - day)(seed), where seed = K_releases."""
    if not 0 <= day <= releases:
        raise ValueError(f"day {day} outside 0..{releases}")
    key = seed
    for _ in range(releases - day):
        key = sha256(key)
    return key


# --------------------------------------------------------------------------- #
# Database
# --------------------------------------------------------------------------- #

def connect(path: str | Path) -> sqlite3.Connection:
    conn = sqlite3.connect(path, check_same_thread=False)
    conn.row_factory = sqlite3.Row
    conn.executescript(SCHEMA.read_text())
    return conn


def create_calendar(conn: sqlite3.Connection, name: str, scheme: str, releases: int,
                    start: int, period: int) -> None:
    if scheme not in SCHEMES:
        raise ValueError(f"unknown scheme {scheme!r}")
    if releases < 1 or period < 1:
        raise ValueError("releases and period must be positive")
    with conn:
        seed = secrets.token_bytes(KEY_SIZE) if scheme == "chain" else None
        cur = conn.execute(
            "INSERT INTO calendar (name, scheme, releases, start_time, period, seed) "
            "VALUES (?, ?, ?, ?, ?, ?)",
            (name, scheme, releases, start, period, seed),
        )
        if scheme == "independent":
            conn.executemany(
                "INSERT INTO release_key (calendar_id, release, key) VALUES (?, ?, ?)",
                ((cur.lastrowid, d, secrets.token_bytes(KEY_SIZE)) for d in range(1, releases + 1)),
            )


def get_calendar(conn: sqlite3.Connection, name: str) -> sqlite3.Row | None:
    return conn.execute("SELECT * FROM calendar WHERE name = ?", (name,)).fetchone()


def current_release(cal: sqlite3.Row, now: float) -> int:
    """Number of releases that are out at time ``now`` (0..N)."""
    if now < cal["start_time"]:
        return 0
    return min(cal["releases"], int((now - cal["start_time"]) // cal["period"]) + 1)


class KeyRelease:
    """Answers key requests for one database. Chain keys are cached per day,
    since the released key only changes once per period."""

    def __init__(self, conn: sqlite3.Connection, cache: bool = True):
        self.conn = conn
        self._chain = lru_cache(maxsize=1024)(chain_key) if cache else chain_key

    def keys_for(self, cal: sqlite3.Row, have: int, day: int) -> bytes:
        if day <= have:
            return b""
        if cal["scheme"] == "chain":
            return self._chain(cal["seed"], cal["releases"], day)
        rows = self.conn.execute(
            "SELECT key FROM release_key WHERE calendar_id = ? AND release > ? AND release <= ? "
            "ORDER BY release",
            (cal["id"], have, day),
        ).fetchall()
        return b"".join(r["key"] for r in rows)

    def all_keys(self, cal: sqlite3.Row) -> list[bytes]:
        """Every release key K_1..K_N (for the build tool, never served)."""
        if cal["scheme"] == "chain":
            keys = [cal["seed"]]
            for _ in range(cal["releases"] - 1):
                keys.append(sha256(keys[-1]))
            return keys[::-1]
        return [bytes(self.keys_for(cal, d - 1, d)) for d in range(1, cal["releases"] + 1)]


# --------------------------------------------------------------------------- #
# HTTP
# --------------------------------------------------------------------------- #

def make_handler(release: KeyRelease, allow_time_override: bool):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"
        server_version = "HashChainKeyServer/1.0"
        sys_version = ""

        def log_message(self, fmt, *args):  # keep benchmark output quiet
            if not getattr(self.server, "quiet", False):
                super().log_message(fmt, *args)

        def _send(self, status: int, body: bytes, ctype: str) -> None:
            self.send_response(status)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def _error(self, status: int, msg: str) -> None:
            self._send(status, json.dumps({"error": msg}).encode(), "application/json")

        def do_GET(self) -> None:
            url = urlparse(self.path)
            parts = [p for p in url.path.split("/") if p]
            query = parse_qs(url.query)
            if len(parts) < 2 or parts[0] != "calendars" or len(parts) > 3:
                return self._error(HTTPStatus.NOT_FOUND, "not found")
            cal = get_calendar(release.conn, parts[1])
            if cal is None:
                return self._error(HTTPStatus.NOT_FOUND, "unknown calendar")

            now = time.time()
            if "at" in query:
                if not allow_time_override:
                    return self._error(HTTPStatus.FORBIDDEN, "time override disabled")
                now = float(query["at"][0])
            day = current_release(cal, now)

            if len(parts) == 2:
                meta = {k: cal[k] for k in ("name", "scheme", "releases", "start_time", "period")}
                meta.update(now=now, current=day)
                return self._send(HTTPStatus.OK, json.dumps(meta).encode(), "application/json")

            if parts[2] != "keys":
                return self._error(HTTPStatus.NOT_FOUND, "not found")
            try:
                have = int(query.get("have", ["0"])[0])
            except ValueError:
                return self._error(HTTPStatus.BAD_REQUEST, "have must be an integer")
            have = max(0, min(have, cal["releases"]))
            body = struct.pack(">I", day) + release.keys_for(cal, have, day)
            self._send(HTTPStatus.OK, body, "application/octet-stream")

    return Handler


# --------------------------------------------------------------------------- #
# CLI
# --------------------------------------------------------------------------- #

def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--db", default="keys.db", help="SQLite database file")
    sub = ap.add_subparsers(dest="cmd", required=True)

    c = sub.add_parser("create", help="create a release calendar")
    c.add_argument("name")
    c.add_argument("--scheme", choices=SCHEMES, default="chain")
    c.add_argument("--releases", type=int, required=True)
    c.add_argument("--period", type=int, default=86400, help="seconds between releases")
    c.add_argument("--start", type=int, default=None, help="unix time of release 1 (default: now)")

    e = sub.add_parser("export", help="write K_1..K_N to a file for the build tool")
    e.add_argument("name")
    e.add_argument("out")

    sub.add_parser("list", help="list calendars")

    s = sub.add_parser("serve", help="run the HTTP key server")
    s.add_argument("--host", default="127.0.0.1")
    s.add_argument("--port", type=int, default=8080)
    s.add_argument("--allow-time-override", action="store_true",
                   help="accept ?at=UNIX to simulate other dates (testing/benchmarks only)")
    s.add_argument("--quiet", action="store_true")

    args = ap.parse_args(argv)
    conn = connect(args.db)
    release = KeyRelease(conn)

    if args.cmd == "create":
        start = int(time.time()) if args.start is None else args.start
        create_calendar(conn, args.name, args.scheme, args.releases, start, args.period)
        print(f"created {args.name}: {args.scheme}, {args.releases} releases every {args.period}s from {start}")
    elif args.cmd == "export":
        cal = get_calendar(conn, args.name)
        if cal is None:
            print(f"unknown calendar {args.name}", file=sys.stderr)
            return 1
        Path(args.out).write_bytes(b"".join(release.all_keys(cal)))
        print(f"wrote {cal['releases']} keys to {args.out}")
    elif args.cmd == "list":
        for cal in conn.execute("SELECT * FROM calendar ORDER BY id"):
            print(f"{cal['name']}\t{cal['scheme']}\t{cal['releases']} releases\t"
                  f"start={cal['start_time']}\tperiod={cal['period']}s\t"
                  f"current={current_release(cal, time.time())}")
    elif args.cmd == "serve":
        httpd = ThreadingHTTPServer((args.host, args.port), make_handler(release, args.allow_time_override))
        httpd.quiet = args.quiet
        print(f"serving on http://{args.host}:{args.port}", flush=True)
        try:
            httpd.serve_forever()
        except KeyboardInterrupt:
            pass
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
