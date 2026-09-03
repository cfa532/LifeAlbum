import type { DeviceIdentityMetadata } from "./deviceIdentity";

export const OWNER_SESSION_KEY = "lifedrive.owner-session.v3";

export type OwnerSession = {
  appId: string;
  createdAt: number;
  sid: string;
  uid: string;
  deviceLabel: string;
  publicUsername: string;
  authMode: "leither-key";
};

type LoginReply = {
  Sid?: unknown;
  Uid?: unknown;
  sid?: unknown;
  uid?: unknown;
  data?: unknown;
};

function recordOf(value: unknown): LoginReply | null {
  return value && typeof value === "object" ? value as LoginReply : null;
}

export function normalizeLoginReply(value: unknown, identity: DeviceIdentityMetadata): OwnerSession {
  const outer = recordOf(value);
  const reply = recordOf(outer?.data) || outer;
  const sid = typeof reply?.Sid === "string" ? reply.Sid : typeof reply?.sid === "string" ? reply.sid : "";
  const uid = typeof reply?.Uid === "string" ? reply.Uid : typeof reply?.uid === "string" ? reply.uid : "";
  if (!sid || !uid || uid !== identity.uid) throw new Error("lifedrive.auth.invalid_login_reply");
  return { appId: identity.appId, createdAt: Date.now(), sid, uid, deviceLabel: identity.label, publicUsername: identity.publicUsername, authMode: "leither-key" };
}

function sessionKey(appId: string) {
  return `${OWNER_SESSION_KEY}:${appId}`;
}

export function readOwnerSession(expectedAppId: string, storage: Pick<Storage, "getItem"> = sessionStorage): OwnerSession | null {
  try {
    const raw = storage.getItem(sessionKey(expectedAppId));
    if (!raw) return null;
    const value = JSON.parse(raw) as Partial<OwnerSession>;
    return value.appId === expectedAppId && typeof value.createdAt === "number" && Number.isFinite(value.createdAt) && value.createdAt > 0 &&
      typeof value.sid === "string" && value.sid && typeof value.uid === "string" && value.uid &&
      typeof value.deviceLabel === "string" && value.deviceLabel && typeof value.publicUsername === "string" &&
      value.authMode === "leither-key"
      ? { appId: expectedAppId, createdAt: value.createdAt, sid: value.sid, uid: value.uid, deviceLabel: value.deviceLabel, publicUsername: value.publicUsername, authMode: "leither-key" }
      : null;
  } catch {
    return null;
  }
}

export function writeOwnerSession(session: OwnerSession, storage: Pick<Storage, "setItem"> = sessionStorage) {
  storage.setItem(sessionKey(session.appId), JSON.stringify(session));
}

export function removeOwnerSession(appId: string, storage: Pick<Storage, "removeItem"> = sessionStorage) {
  storage.removeItem(sessionKey(appId));
}

export function isAuthenticationError(code: string) {
  return /(?:auth|login|session|permission_denied|access_denied|invalid_sid|expired)/i.test(code);
}
