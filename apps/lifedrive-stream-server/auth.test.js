"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { createSidAuthorizer, parseCliJson } = require("./auth");

test("parses the final JSON line after Leither's diagnostic URL", () => {
  const parsed = parseCliJson('http://127.0.0.1:8002/entry?...\n{"exit_code":0,"data":{"result":"{}"},"error":null}\n');
  assert.equal(parsed.exit_code, 0);
});

test("forwards the browser SID separately and accepts a native allow decision", async () => {
  let command = [];
  const authorize = createSidAuthorizer({
    appId: "app-mid",
    randomUUID: () => "request-id",
    async runLeither(args) {
      command = args;
      return 'diagnostic\n{"exit_code":0,"data":{"result":"{\\"success\\":true,\\"data\\":{\\"allowed\\":true}}"},"error":null}\n';
    },
  });
  assert.equal(await authorize("browser-sid"), true);
  const request = new URLSearchParams(command[command.indexOf("-r") + 1]);
  assert.equal(request.get("owner_sid"), "browser-sid");
  assert.equal(request.get("sid"), null);
  assert.equal(request.get("action"), "modify");
});

test("fails closed for missing SIDs, denied replies, and CLI errors", async () => {
  const denied = createSidAuthorizer({ appId: "app-mid", randomUUID: () => "id", async runLeither() { return '{"exit_code":0,"data":{"result":{"success":true,"data":{"allowed":false}}}}'; } });
  assert.equal(await denied(""), false);
  assert.equal(await denied("browser-sid"), false);
  const failed = createSidAuthorizer({ appId: "app-mid", randomUUID: () => "id", async runLeither() { throw new Error("offline"); } });
  assert.equal(await failed("browser-sid"), false);
});
