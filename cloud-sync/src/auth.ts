import { legacyAccounts, type Env } from "./db.ts";
import { defaultRules, roles, type Role } from "./model.ts";
import { APIError, hash, random, sameHash } from "./security.ts";

const usernamePattern = /^[a-z0-9][a-z0-9_-]{2,31}$/;
const saltPattern = /^[a-f0-9]{32}$/;
const verifierPattern = /^[a-f0-9]{64}$/;
const emailPattern = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const installationPattern = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;

type Input = Record<string, unknown>;

interface Credential {
  salt: string;
  verifier_hash: string;
}

function normalizedAccount(input: unknown) {
  return typeof input === "string" ? input.trim().toLowerCase() : "";
}

async function credential(db: D1Database, account: string) {
  return db.prepare("SELECT salt, verifier_hash FROM account_credentials WHERE account_id = ?")
    .bind(account).first<Credential>();
}

const verifierHash = (verifier: string) => hash(`account-password-v1:${verifier}`);

export async function accountSalt(input: Input, env: Env) {
  const account = normalizedAccount(input.account);
  const stored = usernamePattern.test(account) ? await credential(env.DB, account) : null;
  if (!stored) throw new APIError(401, "invalid_login");
  return { salt: stored.salt };
}

export async function authenticate(input: Input, env: Env) {
  const account = normalizedAccount(input.account ?? input.email);
  if (usernamePattern.test(account) && typeof input.verifier === "string" && verifierPattern.test(input.verifier)) {
    const stored = await credential(env.DB, account);
    const match = sameHash(await verifierHash(input.verifier), stored?.verifier_hash ?? "0".repeat(64));
    if (stored && match) return account;
  } else if (account.length <= 254 && emailPattern.test(account) && typeof input.key === "string") {
    const key = input.key.trim();
    if (/^[\w-]{43}$/.test(key)) {
      const expected = legacyAccounts(env)[account];
      const match = sameHash(await hash(key), expected ?? "0".repeat(64));
      if (expected && match) return account;
    }
  }
  throw new APIError(401, "invalid_login");
}

export function deviceDetails(input: Input) {
  const name = typeof input.name === "string" ? input.name.trim() : "";
  if (!name || name.length > 64 || /[\p{Cc}\p{Cf}]/u.test(name) || !roles.includes(input.role as Role)) {
    throw new APIError(400, "invalid_device");
  }
  return { name, role: input.role as Role };
}

export function installationFrom(input: Input) {
  return typeof input.installationId === "string" && installationPattern.test(input.installationId)
    ? input.installationId : null;
}

export async function authorizeDevice(input: Input, env: Env, now: number, registering: boolean) {
  const { name, role } = deviceDetails(input);
  const installationId = installationFrom(input);
  if (!installationId) throw new APIError(400, "invalid_device");

  const token = random(32);
  const tokenHash = await hash(`device:${token}`);
  const account = registering ? normalizedAccount(input.account) : await authenticate(input, env);
  const accountStatement = env.DB.prepare(`
    INSERT ${registering ? "" : "OR IGNORE "}INTO accounts (id, rules_json) VALUES (?, ?)
  `).bind(account, JSON.stringify(defaultRules));

  const statements = [accountStatement];
  if (registering) {
    if (!usernamePattern.test(account)) throw new APIError(400, "invalid_username");
    if (typeof input.salt !== "string" || !saltPattern.test(input.salt) ||
        typeof input.verifier !== "string" || !verifierPattern.test(input.verifier)) {
      throw new APIError(400, "invalid_credential");
    }
    statements.push(env.DB.prepare(`
      INSERT INTO account_credentials (account_id, salt, verifier_hash) VALUES (?, ?, ?)
    `).bind(account, input.salt, await verifierHash(input.verifier)));
  }

  statements.push(env.DB.prepare(`
    INSERT INTO devices (id, account_id, token_hash, name, role, created_at, installation_id, authorized_at)
    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(account_id, installation_id) DO UPDATE SET token_hash = excluded.token_hash,
      name = excluded.name, role = excluded.role, authorized_at = excluded.authorized_at, signed_out_at = NULL
    RETURNING id, name, role
  `).bind(random(16), account, tokenHash, name, role, now, installationId, now));

  try {
    const results = await env.DB.batch(statements);
    return { account, token, device: results.at(-1)!.results[0] };
  } catch (error) {
    if (registering && await credential(env.DB, account)) throw new APIError(409, "account_exists");
    throw error;
  }
}
