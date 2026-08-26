"use strict";

function parseCliJson(output) {
  const lines = String(output || "").trim().split(/\r?\n/).filter(Boolean);
  for (let index = lines.length - 1; index >= 0; index -= 1) {
    try { return JSON.parse(lines[index]); } catch (_) {}
  }
  throw new Error("Leither did not return JSON");
}

function createSidAuthorizer({ appId, runLeither, randomUUID }) {
  return async function authorizeSid(sid) {
    if (typeof sid !== "string" || !sid || sid.length > 1024) return false;
    const request = new URLSearchParams({
      aid: appId,
      ver: "last",
      api_version: "v1",
      request_id: `stream_auth_${randomUUID()}`,
      owner_sid: sid,
      action: "modify",
      resource_kind: "file",
      resource_id: "lifeDrive",
    }).toString();
    try {
      const output = await runLeither(["lpki", "runapp", "--id", appId, "--app-ver", "last", "access_check", "-r", request, "--json"], 30000);
      const cliReply = parseCliJson(output);
      const cliData = cliReply && cliReply.exit_code === 0 ? cliReply.data : cliReply;
      const envelope = cliData && typeof cliData.result === "string"
        ? JSON.parse(cliData.result)
        : cliData && cliData.result && typeof cliData.result === "object"
          ? cliData.result
          : cliData;
      return Boolean(envelope && envelope.success === true && envelope.data && envelope.data.allowed === true);
    } catch (_) {
      return false;
    }
  };
}

module.exports = { createSidAuthorizer, parseCliJson };
