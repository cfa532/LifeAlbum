import assert from "node:assert/strict";
import test from "node:test";
import { isAuthenticationError, normalizeLoginReply, OWNER_SESSION_KEY, readOwnerSession, removeOwnerSession, writeOwnerSession } from "./ownerAuth.ts";

function storage() {
  const values = new Map<string, string>();
  return {
    getItem: (key: string) => values.get(key) ?? null,
    setItem: (key: string, value: string) => { values.set(key, value); },
    removeItem: (key: string) => { values.delete(key); },
  };
}

test("normalizes the native Leither Login reply", () => {
  const identity = { appId: "app-identity", uid: "uid-1", label: "MacBook", publicUsername: "drive", keyType: "sodiumv2" as const };
  const session = normalizeLoginReply({ Sid: "sid-1", Uid: "uid-1" }, identity);
  assert.deepEqual({ ...session, createdAt: 0 }, { appId: "app-identity", createdAt: 0, sid: "sid-1", uid: "uid-1", deviceLabel: "MacBook", publicUsername: "drive", authMode: "leither-key" });
});

test("rejects a reply that does not contain both native identifiers", () => {
  const identity = { appId: "app-identity", uid: "uid-1", label: "MacBook", publicUsername: "drive", keyType: "sodiumv2" as const };
  assert.throws(() => normalizeLoginReply({ Sid: "sid-only" }, identity), /lifedrive\.auth\.invalid_login_reply/);
  assert.throws(() => normalizeLoginReply({ Sid: "sid-1", Uid: "another-user" }, identity), /lifedrive\.auth\.invalid_login_reply/);
});

test("keeps the SID in session storage and removes it on logout", () => {
  const store = storage();
  const session = { appId: "app-identity", createdAt: 123456, sid: "sid-1", uid: "uid-1", deviceLabel: "MacBook", publicUsername: "drive", authMode: "leither-key" as const };
  writeOwnerSession(session, store);
  assert.deepEqual(readOwnerSession("app-identity", store), session);
  assert.match(store.getItem(`${OWNER_SESSION_KEY}:app-identity`) || "", /sid-1/);
  removeOwnerSession("app-identity", store);
  assert.equal(readOwnerSession("app-identity", store), null);
});

test("recognizes native session and permission failures", () => {
  assert.equal(isAuthenticationError("lifedrive.security.permission_denied"), true);
  assert.equal(isAuthenticationError("invalid sid: session expired"), true);
  assert.equal(isAuthenticationError("lifedrive.file.already_exists"), false);
});
