-- One row per release calendar (e.g. one advent event).
-- chain:       seed holds K_N, the last key of the chain; release_key is unused.
-- independent: seed is NULL and every release key is stored in release_key.
CREATE TABLE IF NOT EXISTS calendar (
    id         INTEGER PRIMARY KEY,
    name       TEXT    NOT NULL UNIQUE,
    scheme     TEXT    NOT NULL CHECK (scheme IN ('chain', 'independent')),
    releases   INTEGER NOT NULL CHECK (releases > 0),
    start_time INTEGER NOT NULL,          -- unix time when release 1 unlocks
    period     INTEGER NOT NULL CHECK (period > 0),  -- seconds between releases
    seed       BLOB    CHECK (seed IS NULL OR length(seed) = 32)
);

CREATE TABLE IF NOT EXISTS release_key (
    calendar_id INTEGER NOT NULL REFERENCES calendar (id) ON DELETE CASCADE,
    release     INTEGER NOT NULL,
    key         BLOB    NOT NULL CHECK (length(key) = 32),
    PRIMARY KEY (calendar_id, release)
) WITHOUT ROWID;
