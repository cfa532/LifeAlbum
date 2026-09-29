"use strict";

const http = require("http");
const fs = require("fs");
const crypto = require("crypto");
const path = require("path");
const { execFile } = require("child_process");
const { promisify } = require("util");

const execFileAsync = promisify(execFile);

const HOST = process.env.INOKU_REGISTRY_HOST || "127.0.0.1";
const PORT = Number(process.env.INOKU_REGISTRY_PORT || 8020);
const WORKDIR = process.env.INOKU_REGISTRY_WORKDIR || process.cwd();
const REGISTER_SCRIPT = process.env.INOKU_REGISTRY_REGISTER_SCRIPT || path.join(__dirname, "register-username.sh");
const ENROLLMENT_SECRET = process.env.INOKU_REGISTRY_ENROLLMENT_SECRET || "";
const ENROLLMENT_CODES_FILE = process.env.INOKU_REGISTRY_ENROLLMENT_CODES_FILE || path.join(WORKDIR, "enrollment-codes.sha256");
const ENROLLMENT_RECEIPTS_FILE = process.env.INOKU_REGISTRY_ENROLLMENT_RECEIPTS_FILE || path.join(WORKDIR, "enrollment-receipts.json");
const REQUIRE_ENROLLMENT = process.env.INOKU_REGISTRY_REQUIRE_ENROLLMENT === "1"
  && process.env.INOKU_REGISTRY_ALLOW_OPEN_REGISTRATION !== "1";
const MAX_BODY_SIZE = 8 * 1024;
const WINDOW_MS = 10 * 60 * 1000;
const REQUEST_LIMIT = Number(process.env.INOKU_REGISTRY_REQUEST_LIMIT || 20);

if (REQUIRE_ENROLLMENT && !ENROLLMENT_SECRET && !fs.existsSync(ENROLLMENT_CODES_FILE)) {
  throw new Error("Issue an enrollment code or configure INOKU_REGISTRY_ENROLLMENT_SECRET before starting the registry");
}

const attempts = new Map();
let registrationQueue = Promise.resolve();

function headers(contentType = "application/json; charset=utf-8") {
  return {
    "Content-Type": contentType,
    "Cache-Control": "no-store",
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "no-referrer",
  };
}

function sendJson(res, status, body, extra = {}) {
  const data = Buffer.from(JSON.stringify(body));
  res.writeHead(status, { ...headers(), ...extra, "Content-Length": data.length });
  res.end(data);
}

async function readJson(req) {
  const chunks = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > MAX_BODY_SIZE) throw Object.assign(new Error("request too large"), { code: "BODY_TOO_LARGE" });
    chunks.push(chunk);
  }
  return JSON.parse(Buffer.concat(chunks).toString("utf8") || "{}");
}

function requestAddress(req) {
  const forwarded = String(req.headers["x-forwarded-for"] || "").split(",")[0].trim();
  return forwarded || req.socket.remoteAddress || "unknown";
}

function withinRateLimit(req) {
  const key = requestAddress(req);
  const now = Date.now();
  const recent = (attempts.get(key) || []).filter(time => now - time < WINDOW_MS);
  recent.push(now);
  attempts.set(key, recent);
  return recent.length <= REQUEST_LIMIT;
}

function constantTimeEqual(left, right) {
  const a = crypto.createHash("sha256").update(String(left)).digest();
  const b = crypto.createHash("sha256").update(String(right)).digest();
  return crypto.timingSafeEqual(a, b);
}

function readReceipts() {
  try {
    const value = JSON.parse(fs.readFileSync(ENROLLMENT_RECEIPTS_FILE, "utf8"));
    return value && typeof value === "object" && !Array.isArray(value) ? value : {};
  } catch (_) { return {}; }
}

function enrollmentTicket(value, username, appMid) {
  if (!REQUIRE_ENROLLMENT) return { type: "open" };
  if (ENROLLMENT_SECRET && constantTimeEqual(value || "", ENROLLMENT_SECRET)) return { type: "shared" };
  const digest = crypto.createHash("sha256").update(String(value || "")).digest("hex");
  const receipt = readReceipts()[digest];
  if (receipt && receipt.username === username && receipt.app_mid === appMid) return { type: "receipt", digest, data: receipt };
  let hashes = [];
  try { hashes = fs.readFileSync(ENROLLMENT_CODES_FILE, "utf8").split(/\r?\n/).map(line => line.trim().toLowerCase()).filter(line => /^[a-f0-9]{64}$/.test(line)); }
  catch (_) {}
  const match = hashes.find(hash => constantTimeEqual(hash, digest));
  return match ? { type: "single_use", digest: match } : null;
}

function saveEnrollmentReceipt(ticket, data) {
  if (!ticket || ticket.type !== "single_use") return;
  const receipts = readReceipts();
  receipts[ticket.digest] = { ...data, registered_at: new Date().toISOString() };
  const temporary = `${ENROLLMENT_RECEIPTS_FILE}.${process.pid}.${crypto.randomUUID()}.tmp`;
  fs.writeFileSync(temporary, `${JSON.stringify(receipts, null, 2)}\n`, { mode: 0o600 });
  fs.renameSync(temporary, ENROLLMENT_RECEIPTS_FILE);
}

function consumeEnrollment(ticket) {
  if (!ticket || ticket.type !== "single_use") return;
  const current = fs.readFileSync(ENROLLMENT_CODES_FILE, "utf8").split(/\r?\n/);
  const remaining = current.filter(line => line.trim().toLowerCase() !== ticket.digest);
  const temporary = `${ENROLLMENT_CODES_FILE}.${process.pid}.${crypto.randomUUID()}.tmp`;
  fs.writeFileSync(temporary, `${remaining.filter(Boolean).join("\n")}${remaining.some(Boolean) ? "\n" : ""}`, { mode: 0o600 });
  fs.renameSync(temporary, ENROLLMENT_CODES_FILE);
}

function validUsername(value) {
  return typeof value === "string" && /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(value);
}

function validMid(value) {
  return typeof value === "string" && /^[A-Za-z0-9_-]{8,256}$/.test(value);
}

function serialize(operation) {
  const result = registrationQueue.then(operation, operation);
  registrationQueue = result.catch(() => undefined);
  return result;
}

async function register(username, appMid) {
  try {
    const result = await execFileAsync(REGISTER_SCRIPT, [username, appMid], {
      cwd: WORKDIR,
      env: { ...process.env, INOKU_REGISTRY_WORKDIR: WORKDIR },
      encoding: "utf8",
      maxBuffer: 8 * 1024 * 1024,
      timeout: 5 * 60 * 1000,
    });
    const output = `${result.stdout || ""}\n${result.stderr || ""}`;
    const usernameMid = output.match(/^Username MID:\s*(\S+)\s*$/m)?.[1] || "";
    if (!validMid(usernameMid)) throw new Error("registry did not return a username MID");
    return { username, username_mid: usernameMid, app_mid: appMid, domain: `${username}.lepan.org` };
  } catch (error) {
    const output = `${error?.stdout || ""}\n${error?.stderr || ""}`;
    if (/app_already_registered/i.test(output)) {
      error.code = "inoku.registry.app_already_registered";
      error.retryable = false;
    } else if (/already registered|already in use|username_taken/i.test(output)) {
      error.code = "inoku.registry.username_taken";
      error.retryable = false;
    } else {
      error.code = "inoku.registry.registration_failed";
      error.retryable = true;
    }
    throw error;
  }
}

async function checkUsername(username) {
  try {
    const result = await execFileAsync(REGISTER_SCRIPT, ["--check", username], {
      cwd: WORKDIR,
      env: { ...process.env, INOKU_REGISTRY_WORKDIR: WORKDIR },
      encoding: "utf8",
      maxBuffer: 8 * 1024 * 1024,
      timeout: 2 * 60 * 1000,
    });
    const output = `${result.stdout || ""}\n${result.stderr || ""}`;
    const usernameMid = output.match(/^Username MID:\s*(\S+)\s*$/m)?.[1] || "";
    if (!validMid(usernameMid)) throw new Error("registry did not return a username MID");
    return { username, available: true, domain: `${username}.lepan.org` };
  } catch (error) {
    const output = `${error?.stdout || ""}\n${error?.stderr || ""}`;
    if (/already registered|already in use|username_taken/i.test(output)) {
      error.code = "inoku.registry.username_taken";
      error.retryable = false;
    } else {
      error.code = "inoku.registry.availability_failed";
      error.retryable = true;
    }
    throw error;
  }
}

const server = http.createServer(async (req, res) => {
  try {
    const url = new URL(req.url || "/", `http://${req.headers.host || "localhost"}`);
    if (req.method === "GET" && url.pathname === "/health") {
      sendJson(res, 200, { success: true, data: { service: "InokuRegistryServer", status: "ready", version: "6", registration: REQUIRE_ENROLLMENT ? "enrollment" : "self_service", records: "private" } });
      return;
    }
    const isCheck = req.method === "POST" && url.pathname === "/v1/usernames/check";
    const isRegister = req.method === "POST" && url.pathname === "/v1/usernames/register";
    if (!isCheck && !isRegister) {
      sendJson(res, 404, { success: false, error: { code: "inoku.registry.not_found", retryable: false } });
      return;
    }
    if (!withinRateLimit(req)) {
      sendJson(res, 429, { success: false, error: { code: "inoku.registry.rate_limited", retryable: true } }, { "Retry-After": "600" });
      return;
    }
    if (!String(req.headers["content-type"] || "").toLowerCase().startsWith("application/json")) {
      sendJson(res, 415, { success: false, error: { code: "inoku.registry.json_required", retryable: false } });
      return;
    }
    const body = await readJson(req);
    const username = typeof body.username === "string" ? body.username.trim().toLowerCase() : "";
    const appMid = typeof body.app_mid === "string" ? body.app_mid.trim() : "";
    if (!validUsername(username)) {
      sendJson(res, 400, { success: false, error: { code: "inoku.registry.invalid_username", retryable: false } });
      return;
    }
    if (isRegister && !validMid(appMid)) {
      sendJson(res, 400, { success: false, error: { code: "inoku.registry.invalid_app_mid", retryable: false } });
      return;
    }
    if (isCheck) {
      try {
        const data = await serialize(() => checkUsername(username));
        sendJson(res, 200, { success: true, data });
      } catch (error) {
        const code = error.code || "inoku.registry.availability_failed";
        const status = code === "inoku.registry.username_taken" ? 409 : 503;
        sendJson(res, status, { success: false, error: { code, retryable: error.retryable !== false } });
      }
      return;
    }
    try {
      const data = await serialize(async () => {
        const ticket = enrollmentTicket(body.enrollment_code || "", username, appMid);
        if (!ticket) {
          const error = new Error("enrollment required");
          error.code = "inoku.registry.enrollment_required";
          error.retryable = false;
          throw error;
        }
        if (ticket.type === "receipt") return ticket.data;
        const registered = await register(username, appMid);
        saveEnrollmentReceipt(ticket, registered);
        consumeEnrollment(ticket);
        return registered;
      });
      console.log(`[InokuRegistry] registered username=${username} app=${crypto.createHash("sha256").update(appMid).digest("hex").slice(0, 12)}`);
      sendJson(res, 201, {
        success: true,
        data: { username: data.username, domain: data.domain, registered: true },
      });
    } catch (error) {
      const code = error.code || "inoku.registry.registration_failed";
      console.error(`[InokuRegistry] registration failed username=${username} code=${code}`);
      const status = code === "inoku.registry.username_taken" || code === "inoku.registry.app_already_registered" ? 409 : code === "inoku.registry.enrollment_required" ? 403 : 503;
      sendJson(res, status, {
        success: false,
        error: { code, retryable: error.retryable !== false },
      });
    }
  } catch (error) {
    const status = error?.code === "BODY_TOO_LARGE" ? 413 : 400;
    sendJson(res, status, { success: false, error: { code: "inoku.registry.invalid_request", retryable: false } });
  }
});

server.requestTimeout = 6 * 60 * 1000;
server.headersTimeout = 6 * 60 * 1000 + 1000;
server.listen(PORT, HOST, () => console.log(`[InokuRegistry] listening on http://${HOST}:${PORT}`));

process.on("SIGTERM", () => server.close(() => process.exit(0)));
process.on("SIGINT", () => server.close(() => process.exit(0)));
