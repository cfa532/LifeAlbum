"use strict";

const http = require("http");
const fs = require("fs");
const path = require("path");
const crypto = require("crypto");
const { execFile } = require("child_process");
const { promisify } = require("util");

const execFileAsync = promisify(execFile);

const HOST = process.env.LIFEDRIVE_SETUP_HOST || "0.0.0.0";
const PORT = Number(process.env.LIFEDRIVE_SETUP_PORT || 8010);
const LEITHER_WORKDIR = process.env.LIFEDRIVE_WORKDIR || "/home/pi/demo";
const APP_NAME = process.env.LIFEDRIVE_APP_NAME || "lifeDrive";
const APP_DIR = process.env.LIFEDRIVE_APP_DIR || path.join(LEITHER_WORKDIR, APP_NAME);
const PUBLISH_SCRIPT = process.env.LIFEDRIVE_PUBLISH_SCRIPT || path.join(APP_DIR, "lifeDrive.sh");
const OWNER_SCRIPT = process.env.LIFEDRIVE_OWNER_SCRIPT || path.join(APP_DIR, "lifeDrive-owner.sh");
const PUBLICATION_STATE = process.env.LIFEDRIVE_PUBLICATION_STATE || path.join(LEITHER_WORKDIR, `${APP_NAME}.appid`);
const OWNER_STATE = process.env.LIFEDRIVE_OWNER_STATE || path.join(LEITHER_WORKDIR, `${APP_NAME}.owner`);
const DRIVE_STATE = process.env.LIFEDRIVE_DRIVE_STATE || path.join(LEITHER_WORKDIR, `${APP_NAME}.drivemid`);
const SETUP_STATE = process.env.LIFEDRIVE_SETUP_STATE || path.join(LEITHER_WORKDIR, `${APP_NAME}.setup.json`);
const SETUP_CODE_FILE = process.env.LIFEDRIVE_SETUP_CODE_FILE || path.join(LEITHER_WORKDIR, `${APP_NAME}.setup-code`);
const REGISTRY_URL = process.env.LIFEDRIVE_REGISTRY_URL || "";
const PRELOADED_REGISTRATION_CODE = process.env.LIFEDRIVE_REGISTRATION_CODE || "";
const PUBLIC_DIR = path.join(__dirname, "public");
const MAX_BODY_SIZE = 16 * 1024;
const SESSION_TTL_MS = 30 * 60 * 1000;
const CLAIM_WINDOW_MS = 10 * 60 * 1000;
const CLAIM_LIMIT = 6;

const sessions = new Map();
const claimAttempts = new Map();
let activeSetup = null;

function initialState() {
  return {
    version: 1,
    phase: "unclaimed",
    app_mid: "",
    owner_name: "",
    username: "",
    domain: "",
    drive_mid: "",
    local_ready: false,
    public_ready: false,
    last_error: null,
    updated_at: new Date().toISOString(),
  };
}

function readText(file) {
  try { return fs.readFileSync(file, "utf8").trim(); } catch (_) { return ""; }
}

function readState() {
  let state = initialState();
  try {
    const parsed = JSON.parse(fs.readFileSync(SETUP_STATE, "utf8"));
    if (parsed && parsed.version === 1) state = { ...state, ...parsed };
  } catch (_) {}

  const appMid = readText(PUBLICATION_STATE);
  const ownerLines = readText(OWNER_STATE).split(/\r?\n/);
  const driveMid = readText(DRIVE_STATE);
  if (isMid(appMid)) state.app_mid = appMid;
  if (isMid(driveMid)) state.drive_mid = driveMid;
  if (ownerLines[0]) state.owner_name = ownerLines[0];
  if (ownerLines[0] && isMid(driveMid)) {
    state.local_ready = true;
    if (!state.public_ready && state.phase !== "running") state.phase = "local_ready";
  }
  if (state.public_ready) state.phase = "complete";
  return state;
}

function writeState(changes) {
  const state = { ...readState(), ...changes, updated_at: new Date().toISOString() };
  fs.mkdirSync(path.dirname(SETUP_STATE), { recursive: true, mode: 0o700 });
  const temporary = `${SETUP_STATE}.${process.pid}.${crypto.randomUUID()}.tmp`;
  fs.writeFileSync(temporary, `${JSON.stringify(state, null, 2)}\n`, { mode: 0o600 });
  fs.renameSync(temporary, SETUP_STATE);
  return state;
}

function publicState() {
  const state = readState();
  return {
    phase: activeSetup ? "running" : state.phase,
    step: activeSetup ? activeSetup.step : "",
    app_mid: state.app_mid,
    owner_name: state.owner_name,
    username: state.username,
    domain: state.domain,
    drive_mid: state.drive_mid,
    local_ready: state.local_ready,
    public_ready: state.public_ready,
    needs_password: !state.owner_name,
    registry_configured: Boolean(REGISTRY_URL),
    registration_code_preloaded: Boolean(PRELOADED_REGISTRATION_CODE),
    last_error: state.last_error,
    updated_at: state.updated_at,
  };
}

function isMid(value) {
  return typeof value === "string" && /^[A-Za-z0-9_-]{8,256}$/.test(value);
}

function validUsername(value) {
  return typeof value === "string" && /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(value);
}

function ensureSetupCode() {
  const existing = readText(SETUP_CODE_FILE);
  if (existing) return existing;
  fs.mkdirSync(path.dirname(SETUP_CODE_FILE), { recursive: true, mode: 0o700 });
  const code = crypto.randomBytes(12).toString("base64url").match(/.{1,4}/g).join("-");
  fs.writeFileSync(SETUP_CODE_FILE, `${code}\n`, { mode: 0o600, flag: "wx" });
  return code;
}

function corsFreeSecurityHeaders(contentType) {
  return {
    "Content-Type": contentType,
    "Cache-Control": "no-store",
    "Content-Security-Policy": "default-src 'self'; style-src 'self'; script-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'",
    "Referrer-Policy": "no-referrer",
    "X-Content-Type-Options": "nosniff",
    "X-Frame-Options": "DENY",
  };
}

function sendJson(res, status, body, headers = {}) {
  const data = Buffer.from(JSON.stringify(body));
  res.writeHead(status, { ...corsFreeSecurityHeaders("application/json; charset=utf-8"), ...headers, "Content-Length": data.length });
  res.end(data);
}

function sendFile(res, filename, contentType) {
  fs.readFile(path.join(PUBLIC_DIR, filename), (error, data) => {
    if (error) return sendJson(res, 404, { success: false, error: { code: "lifedrive.setup.not_found" } });
    res.writeHead(200, { ...corsFreeSecurityHeaders(contentType), "Content-Length": data.length });
    res.end(data);
  });
}

async function readJson(req) {
  const chunks = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > MAX_BODY_SIZE) throw Object.assign(new Error("request too large"), { code: "BODY_TOO_LARGE" });
    chunks.push(chunk);
  }
  if (!chunks.length) return {};
  return JSON.parse(Buffer.concat(chunks).toString("utf8"));
}

function cookieValue(req, name) {
  const cookies = String(req.headers.cookie || "").split(";");
  for (const cookie of cookies) {
    const [key, ...value] = cookie.trim().split("=");
    if (key === name) return decodeURIComponent(value.join("="));
  }
  return "";
}

function isSameOrigin(req) {
  const origin = req.headers.origin;
  if (!origin) return false;
  try {
    const parsed = new URL(origin);
    return parsed.host === req.headers.host && (parsed.protocol === "http:" || parsed.protocol === "https:");
  } catch (_) { return false; }
}

function sessionFor(req) {
  const token = cookieValue(req, "lifedrive_setup");
  const session = token && sessions.get(token);
  if (!session || session.expires_at < Date.now()) {
    if (token) sessions.delete(token);
    return null;
  }
  session.expires_at = Date.now() + SESSION_TTL_MS;
  return session;
}

function constantTimeEqual(left, right) {
  const a = crypto.createHash("sha256").update(String(left)).digest();
  const b = crypto.createHash("sha256").update(String(right)).digest();
  return crypto.timingSafeEqual(a, b);
}

function remoteAddress(req) {
  return req.socket.remoteAddress || "unknown";
}

function claimAllowed(req) {
  const key = remoteAddress(req);
  const now = Date.now();
  const recent = (claimAttempts.get(key) || []).filter(time => now - time < CLAIM_WINDOW_MS);
  recent.push(now);
  claimAttempts.set(key, recent);
  return recent.length <= CLAIM_LIMIT;
}

async function runScript(script, extraEnv, timeout) {
  const result = await execFileAsync(script, [], {
    cwd: LEITHER_WORKDIR,
    env: { ...process.env, ...extraEnv, LIFEDRIVE_WORKDIR: LEITHER_WORKDIR, LIFEDRIVE_APP_NAME: APP_NAME },
    encoding: "utf8",
    maxBuffer: 16 * 1024 * 1024,
    timeout,
  });
  return `${result.stdout || ""}\n${result.stderr || ""}`;
}

async function registerUsername(username, appMid, registrationCode) {
  if (!REGISTRY_URL) {
    const error = new Error("Public address registration is not configured on this device");
    error.code = "lifedrive.setup.registry_not_configured";
    throw error;
  }
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 2 * 60 * 1000);
  try {
    const response = await fetch(REGISTRY_URL, {
      method: "POST",
      headers: { "Content-Type": "application/json", "Accept": "application/json" },
      body: JSON.stringify({ username, app_mid: appMid, enrollment_code: registrationCode }),
      signal: controller.signal,
    });
    const reply = await response.json().catch(() => null);
    if (!response.ok || !reply || reply.success !== true) {
      const error = new Error("Public address registration failed");
      error.code = reply?.error?.code || "lifedrive.setup.registry_unavailable";
      error.retryable = reply?.error?.retryable !== false;
      throw error;
    }
    return reply.data;
  } finally { clearTimeout(timer); }
}

function safeError(error) {
  const code = typeof error?.code === "string" && /^[a-z0-9._-]+$/i.test(error.code)
    ? error.code
    : "lifedrive.setup.failed";
  const messages = {
    "inoku.registry.username_taken": "That public name is already in use. Choose another one.",
    "inoku.registry.enrollment_required": "The registration code was not accepted.",
    "lifedrive.setup.registry_not_configured": "Local setup is ready, but public address registration is not configured.",
    "lifedrive.setup.registry_unavailable": "Local setup is ready, but the public address service could not be reached.",
  };
  return { code, message: messages[code] || "Setup could not finish this step. You can safely try again.", retryable: error?.retryable !== false };
}

async function performSetup(input) {
  let password = input.password;
  try {
    let state = writeState({ phase: "running", username: input.username, last_error: null });
    if (!isMid(state.app_mid)) {
      activeSetup.step = "publishing";
      await runScript(PUBLISH_SCRIPT, {}, 20 * 60 * 1000);
      const appMid = readText(PUBLICATION_STATE);
      if (!isMid(appMid)) throw new Error("LifeDrive publication did not produce an app ID");
      state = writeState({ phase: "published", app_mid: appMid });
    }

    if (!state.local_ready) {
      activeSetup.step = "creating_owner";
      await runScript(OWNER_SCRIPT, {
        LIFEDRIVE_OWNER_NAME: input.owner_name,
        LIFEDRIVE_OWNER_PASSWORD: password,
        LIFEDRIVE_OWNER_PASSWORD_PROVIDED: "1",
      }, 5 * 60 * 1000);
      const ownerName = readText(OWNER_STATE).split(/\r?\n/)[0];
      const driveMid = readText(DRIVE_STATE);
      if (!ownerName || !isMid(driveMid)) throw new Error("LifeDrive owner registration did not finish");
      state = writeState({ phase: "local_ready", owner_name: ownerName, drive_mid: driveMid, local_ready: true });
    }

    activeSetup.step = "registering_address";
    const registration = await registerUsername(
      input.username,
      state.app_mid,
      PRELOADED_REGISTRATION_CODE || input.registration_code
    );
    state = writeState({
      phase: "complete",
      username: registration.username,
      domain: registration.domain,
      public_ready: true,
      last_error: null,
    });
    try { fs.unlinkSync(SETUP_CODE_FILE); } catch (_) {}
    return state;
  } catch (error) {
    const state = readState();
    writeState({ phase: state.local_ready ? "local_ready" : (state.app_mid ? "published" : "unclaimed"), last_error: safeError(error) });
    throw error;
  } finally {
    password = "";
    input.password = "";
  }
}

function beginSetup(input) {
  activeSetup = { step: "starting", started_at: Date.now() };
  const job = performSetup(input);
  activeSetup.promise = job;
  job.catch(() => undefined).finally(() => { activeSetup = null; });
}

async function handleApi(req, res, url) {
  if (req.method === "GET" && url.pathname === "/api/status") {
    sendJson(res, 200, { success: true, data: { ...publicState(), claimed: Boolean(sessionFor(req)) } });
    return;
  }

  if (req.method !== "POST" || !isSameOrigin(req)) {
    sendJson(res, 403, { success: false, error: { code: "lifedrive.setup.same_origin_required" } });
    return;
  }

  if (url.pathname === "/api/claim") {
    if (readState().public_ready) {
      sendJson(res, 409, { success: false, error: { code: "lifedrive.setup.already_complete" } });
      return;
    }
    if (!claimAllowed(req)) {
      sendJson(res, 429, { success: false, error: { code: "lifedrive.setup.too_many_attempts" } });
      return;
    }
    const body = await readJson(req);
    if (!constantTimeEqual(body.code || "", ensureSetupCode())) {
      sendJson(res, 403, { success: false, error: { code: "lifedrive.setup.invalid_code" } });
      return;
    }
    const token = crypto.randomBytes(32).toString("base64url");
    sessions.set(token, { expires_at: Date.now() + SESSION_TTL_MS, address: remoteAddress(req) });
    const secure = String(req.headers["x-forwarded-proto"] || "").toLowerCase() === "https" ? "; Secure" : "";
    sendJson(res, 200, { success: true, data: { ...publicState(), claimed: true } }, {
      "Set-Cookie": `lifedrive_setup=${encodeURIComponent(token)}; HttpOnly; SameSite=Strict; Path=/; Max-Age=${SESSION_TTL_MS / 1000}${secure}`,
    });
    return;
  }

  const session = sessionFor(req);
  if (!session || session.address !== remoteAddress(req)) {
    sendJson(res, 401, { success: false, error: { code: "lifedrive.setup.claim_required" } });
    return;
  }

  if (url.pathname === "/api/setup/start") {
    if (activeSetup) {
      sendJson(res, 409, { success: false, error: { code: "lifedrive.setup.already_running" } });
      return;
    }
    const body = await readJson(req);
    const username = typeof body.username === "string" ? body.username.trim().toLowerCase() : "";
    const ownerName = readState().owner_name || username;
    const password = typeof body.password === "string" ? body.password : "";
    const registrationCode = typeof body.registration_code === "string" ? body.registration_code.trim() : "";
    if (!validUsername(username)) {
      sendJson(res, 400, { success: false, error: { code: "inoku.registry.invalid_username" } });
      return;
    }
    beginSetup({ username, owner_name: ownerName, password, registration_code: registrationCode });
    sendJson(res, 202, { success: true, data: publicState() });
    return;
  }

  sendJson(res, 404, { success: false, error: { code: "lifedrive.setup.not_found" } });
}

const server = http.createServer(async (req, res) => {
  try {
    const url = new URL(req.url || "/", `http://${req.headers.host || "localhost"}`);
    if (url.pathname.startsWith("/api/")) return await handleApi(req, res, url);
    if (req.method !== "GET" && req.method !== "HEAD") return sendJson(res, 405, { success: false, error: { code: "lifedrive.setup.method_not_allowed" } });
    if (url.pathname === "/" || url.pathname === "/index.html") return sendFile(res, "index.html", "text/html; charset=utf-8");
    if (url.pathname === "/styles.css") return sendFile(res, "styles.css", "text/css; charset=utf-8");
    if (url.pathname === "/app.js") return sendFile(res, "app.js", "text/javascript; charset=utf-8");
    return sendJson(res, 404, { success: false, error: { code: "lifedrive.setup.not_found" } });
  } catch (error) {
    const status = error?.code === "BODY_TOO_LARGE" ? 413 : 400;
    sendJson(res, status, { success: false, error: { code: "lifedrive.setup.invalid_request" } });
  }
});

server.requestTimeout = 30 * 1000;
server.headersTimeout = 31 * 1000;
server.listen(PORT, HOST, () => {
  const state = readState();
  console.log(`[LifeDriveSetup] listening on http://${HOST}:${PORT}`);
  if (!state.public_ready) console.log(`[LifeDriveSetup] one-time setup code: ${ensureSetupCode()}`);
});

process.on("SIGTERM", () => server.close(() => process.exit(0)));
process.on("SIGINT", () => server.close(() => process.exit(0)));
