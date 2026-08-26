export const OWNER_SESSION_KEY = "lifedrive.owner-session.v1";

export type OwnerSession = {
  sid: string;
  uid: string;
  username: string;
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

export function normalizeLoginReply(value: unknown, username: string): OwnerSession {
  const outer = recordOf(value);
  const reply = recordOf(outer?.data) || outer;
  const sid = typeof reply?.Sid === "string" ? reply.Sid : typeof reply?.sid === "string" ? reply.sid : "";
  const uid = typeof reply?.Uid === "string" ? reply.Uid : typeof reply?.uid === "string" ? reply.uid : "";
  if (!sid || !uid) throw new Error("lifedrive.auth.invalid_login_reply");
  return { sid, uid, username: username.trim() };
}

export function readOwnerSession(storage: Pick<Storage, "getItem"> = sessionStorage): OwnerSession | null {
  try {
    const raw = storage.getItem(OWNER_SESSION_KEY);
    if (!raw) return null;
    const value = JSON.parse(raw) as Partial<OwnerSession>;
    return typeof value.sid === "string" && value.sid && typeof value.uid === "string" && value.uid && typeof value.username === "string"
      ? { sid: value.sid, uid: value.uid, username: value.username }
      : null;
  } catch {
    return null;
  }
}

export function writeOwnerSession(session: OwnerSession, storage: Pick<Storage, "setItem"> = sessionStorage) {
  storage.setItem(OWNER_SESSION_KEY, JSON.stringify(session));
}

export function removeOwnerSession(storage: Pick<Storage, "removeItem"> = sessionStorage) {
  storage.removeItem(OWNER_SESSION_KEY);
}

export function isAuthenticationError(code: string) {
  return /(?:auth|login|session|permission_denied|access_denied|invalid_sid|expired)/i.test(code);
}
