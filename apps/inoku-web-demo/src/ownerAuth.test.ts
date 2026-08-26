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
  assert.deepEqual(normalizeLoginReply({ Sid: "sid-1", Uid: "uid-1" }, " drive "), { sid: "sid-1", uid: "uid-1", username: "drive" });
  assert.deepEqual(normalizeLoginReply({ data: { sid: "sid-2", uid: "uid-2" } }, "owner"), { sid: "sid-2", uid: "uid-2", username: "owner" });
});

test("rejects a reply that does not contain both native identifiers", () => {
  assert.throws(() => normalizeLoginReply({ Sid: "sid-only" }, "owner"), /lifedrive\.auth\.invalid_login_reply/);
});

test("keeps the SID in session storage and removes it on logout", () => {
  const store = storage();
  const session = { sid: "sid-1", uid: "uid-1", username: "drive" };
  writeOwnerSession(session, store);
  assert.deepEqual(readOwnerSession(store), session);
  assert.match(store.getItem(OWNER_SESSION_KEY) || "", /sid-1/);
  removeOwnerSession(store);
  assert.equal(readOwnerSession(store), null);
});

test("recognizes native session and permission failures", () => {
  assert.equal(isAuthenticationError("lifedrive.security.permission_denied"), true);
  assert.equal(isAuthenticationError("invalid sid: session expired"), true);
  assert.equal(isAuthenticationError("lifedrive.file.already_exists"), false);
});
