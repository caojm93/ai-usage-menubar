import { createHash, randomBytes } from "node:crypto";

const email = process.argv[2]?.trim().toLowerCase();
if (!email || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
  console.error("Usage: npm run account -- you@example.com");
  process.exit(1);
}

const key = randomBytes(32).toString("base64url");
const digest = createHash("sha256").update(key).digest("hex");
console.log("Account:", email);
console.log("Login key:", key);
console.log("SYNC_ACCOUNTS entry:", JSON.stringify({ [email]: digest }));
