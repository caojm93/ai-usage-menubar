import { timingSafeEqual } from "node:crypto";
import { record } from "./model.ts";

export class APIError extends Error {
  constructor(readonly status: number, readonly code: string) { super(code); }
}

export function hex(bytes: Uint8Array) {
  return Array.from(bytes, byte => byte.toString(16).padStart(2, "0")).join("");
}

export const random = (bytes: number) => hex(crypto.getRandomValues(new Uint8Array(bytes)));

export async function hash(value: string) {
  return hex(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value))));
}

export function sameHash(a: string, b: string) {
  return a.length === b.length && timingSafeEqual(
    new TextEncoder().encode(a), new TextEncoder().encode(b),
  );
}

export function bearer(request: Request) {
  return /^Bearer ([a-f0-9]{64})$/.exec(request.headers.get("Authorization") ?? "")?.[1];
}

export async function body(request: Request) {
  if (request.headers.get("Content-Type")?.split(";")[0] !== "application/json" || !request.body) {
    throw new APIError(415, "json_required");
  }
  const reader = request.body.getReader();
  const decoder = new TextDecoder();
  let size = 0;
  let text = "";
  try {
    while (true) {
      const chunk = await reader.read();
      if (chunk.done) break;
      size += chunk.value.byteLength;
      if (size > 65_536) {
        await reader.cancel();
        throw new APIError(413, "body_too_large");
      }
      text += decoder.decode(chunk.value, { stream: true });
    }
    const value = record(JSON.parse(text + decoder.decode()));
    if (value) return value;
  } catch (error) {
    if (error instanceof APIError) throw error;
  }
  throw new APIError(400, "invalid_json");
}

export const sessionCookie = "__Host-ai_usage";

export function cookie(value: string, seconds: number) {
  return `${sessionCookie}=${value}; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=${seconds}`;
}

export function sessionToken(request: Request) {
  return request.headers.get("Cookie")?.split(";").map(item => item.trim().split("="))
    .find(([name, value]) => name === sessionCookie && /^[a-f0-9]{64}$/.test(value ?? ""))?.[1];
}

export function sameOrigin(request: Request) {
  if (request.headers.get("Origin") !== new URL(request.url).origin) {
    throw new APIError(403, "origin_required");
  }
}

export function subscriptionFrom(input: Record<string, unknown>) {
  const keys = record(input.keys);
  if (typeof input.endpoint !== "string" || input.endpoint.length > 2048 ||
      typeof keys?.p256dh !== "string" || !/^[\w-]{87}$/.test(keys.p256dh) ||
      typeof keys.auth !== "string" || !/^[\w-]{22}$/.test(keys.auth)) return null;
  let endpoint: URL;
  try {
    endpoint = new URL(input.endpoint);
  } catch {
    return null;
  }
  const host = endpoint.hostname;
  const allowed = host === "fcm.googleapis.com" || host === "updates.push.services.mozilla.com" ||
    host === "push.apple.com" || host.endsWith(".push.apple.com") ||
    host === "notify.windows.com" || host.endsWith(".notify.windows.com");
  if (!allowed || endpoint.protocol !== "https:" || endpoint.port || endpoint.username ||
      endpoint.password || endpoint.hash || endpoint.pathname === "/") return null;
  return { endpoint: endpoint.href, keys: { p256dh: keys.p256dh, auth: keys.auth } };
}
