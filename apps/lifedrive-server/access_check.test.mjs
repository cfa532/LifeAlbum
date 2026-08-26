import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import vm from "node:vm";

const source = await readFile(new URL("./access_check.js", import.meta.url), "utf8");

function execute(request, overrides = {}) {
  const calls = [];
  const lapi = {
    BELoginAsAuthor() { calls.push(["BELoginAsAuthor"]); return "author-sid"; },
    MMCreate(...args) { calls.push(["MMCreate", ...args]); return "drive-mid"; },
    MMOpen(...args) { calls.push(["MMOpen", ...args]); return "mimei-session"; },
    GetVar(...args) { calls.push(["GetVar", ...args]); return "owner-uid"; },
    Debug() {},
    ...overrides,
  };
  const result = vm.runInNewContext(source, { request: { aid: "app-mid", api_version: "v1", request_id: "test", resource_id: "lifeDrive", ...request }, args: [], lapi });
  return { result, calls };
}

test("an absent native SID is denied without touching the drive", () => {
  const { result, calls } = execute({ action: "view", resource_kind: "drive" });
  assert.equal(result.success, true);
  assert.equal(result.data.allowed, false);
  assert.equal(result.data.reason_code, "lifedrive.auth.required");
  assert.deepEqual(calls, []);
});

test("read authorization opens the last version with the caller SID", () => {
  const { result, calls } = execute({ sid: "owner-sid", action: "view", resource_kind: "file" });
  assert.equal(result.data.allowed, true);
  assert.equal(result.data.uid, "owner-uid");
  assert.deepEqual(calls.find(call => call[0] === "MMOpen"), ["MMOpen", "owner-sid", "drive-mid", "last"]);
});

test("write authorization requires access to the current version", () => {
  const { result, calls } = execute({ sid: "owner-sid", action: "modify", resource_kind: "folder" });
  assert.equal(result.data.allowed, true);
  assert.deepEqual(calls.find(call => call[0] === "MMOpen"), ["MMOpen", "owner-sid", "drive-mid", "cur"]);
});

test("the stream companion can forward the browser SID separately from its CLI session", () => {
  const { result, calls } = execute({ sid: "cli-author-sid", owner_sid: "browser-owner-sid", action: "modify", resource_kind: "file" });
  assert.equal(result.data.allowed, true);
  assert.deepEqual(calls.find(call => call[0] === "MMOpen"), ["MMOpen", "browser-owner-sid", "drive-mid", "cur"]);
});

test("an invalid or unauthorized SID fails closed", () => {
  const { result } = execute({ sid: "bad-sid", action: "delete", resource_kind: "file" }, { MMOpen() { throw new Error("permission denied"); } });
  assert.equal(result.success, true);
  assert.equal(result.data.allowed, false);
  assert.equal(result.data.reason_code, "lifedrive.security.permission_denied");
});
