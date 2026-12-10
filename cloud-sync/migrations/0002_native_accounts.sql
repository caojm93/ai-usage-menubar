CREATE TABLE account_credentials (
    account_id TEXT PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE,
    salt TEXT NOT NULL,
    verifier_hash TEXT NOT NULL
);

ALTER TABLE devices ADD COLUMN installation_id TEXT;
ALTER TABLE devices ADD COLUMN authorized_at INTEGER;
ALTER TABLE devices ADD COLUMN signed_out_at INTEGER;
CREATE UNIQUE INDEX devices_account_installation ON devices(account_id, installation_id);
