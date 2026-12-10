CREATE TABLE accounts (
    id TEXT PRIMARY KEY,
    monitor_device_id TEXT,
    rules_json TEXT NOT NULL
);

CREATE TABLE sessions (
    id TEXT PRIMARY KEY,
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    created_at INTEGER NOT NULL,
    expires_at INTEGER NOT NULL
);
CREATE INDEX sessions_expiry ON sessions(expires_at);

CREATE TABLE devices (
    id TEXT PRIMARY KEY,
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    token_hash TEXT NOT NULL UNIQUE,
    name TEXT NOT NULL,
    role TEXT NOT NULL CHECK (role IN ('collector', 'viewer', 'hybrid')),
    created_at INTEGER NOT NULL,
    last_seen_at INTEGER,
    report_at INTEGER,
    report_version TEXT
);
CREATE INDEX devices_account ON devices(account_id, created_at);

CREATE TABLE pairings (
    code TEXT PRIMARY KEY,
    proof_hash TEXT NOT NULL,
    device_id TEXT NOT NULL UNIQUE,
    name TEXT NOT NULL,
    role TEXT NOT NULL,
    expires_at INTEGER NOT NULL,
    account_id TEXT REFERENCES accounts(id) ON DELETE CASCADE,
    claimed_at INTEGER
);
CREATE INDEX pairings_expiry ON pairings(expires_at);

CREATE TABLE snapshots (
    device_id TEXT NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
    provider TEXT NOT NULL,
    payload TEXT NOT NULL,
    attempted_at INTEGER NOT NULL,
    auth_failures INTEGER NOT NULL DEFAULT 0,
    auth_since INTEGER,
    PRIMARY KEY (device_id, provider)
);

CREATE TABLE usage_history (
    device_id TEXT NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
    provider TEXT NOT NULL,
    kind TEXT NOT NULL,
    hour INTEGER NOT NULL,
    sampled_at INTEGER NOT NULL,
    used_percent REAL NOT NULL,
    resets_at INTEGER NOT NULL,
    PRIMARY KEY (device_id, provider, kind, hour)
);
CREATE INDEX usage_history_hour ON usage_history(hour);

CREATE TABLE alerts (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    device_id TEXT NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
    provider TEXT NOT NULL,
    kind TEXT NOT NULL,
    type TEXT NOT NULL,
    cycle INTEGER NOT NULL,
    used_percent REAL,
    created_at INTEGER NOT NULL,
    UNIQUE (device_id, provider, kind, type, cycle)
);
CREATE INDEX alerts_account ON alerts(account_id, id);
CREATE INDEX alerts_created ON alerts(created_at);

CREATE TABLE subscriptions (
    id INTEGER PRIMARY KEY,
    session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
    endpoint TEXT NOT NULL UNIQUE,
    p256dh TEXT NOT NULL,
    auth TEXT NOT NULL,
    created_at INTEGER NOT NULL
);
CREATE INDEX subscriptions_session ON subscriptions(session_id);

CREATE TABLE deliveries (
    alert_id INTEGER NOT NULL REFERENCES alerts(id) ON DELETE CASCADE,
    subscription_id INTEGER NOT NULL REFERENCES subscriptions(id) ON DELETE CASCADE,
    attempts INTEGER NOT NULL DEFAULT 0,
    next_at INTEGER NOT NULL,
    done INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (alert_id, subscription_id)
);
CREATE INDEX deliveries_due ON deliveries(next_at) WHERE done = 0;
