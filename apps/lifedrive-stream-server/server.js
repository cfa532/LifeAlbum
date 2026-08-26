"use strict";

const http = require("http");
const fs = require("fs");
const os = require("os");
const path = require("path");
const crypto = require("crypto");
const { Transform } = require("stream");
const { pipeline } = require("stream/promises");
const { execFile } = require("child_process");
const { promisify } = require("util");
const { createSidAuthorizer } = require("./auth");

const execFileAsync = promisify(execFile);

const PORT = Number(process.env.LIFEDRIVE_STREAM_PORT || 8011);
const HOST = process.env.LIFEDRIVE_STREAM_HOST || "127.0.0.1";
const LEITHER_PATH = process.env.LIFEDRIVE_LEITHER_PATH || "/home/pi/demo/Leither";
const LEITHER_WORKDIR = process.env.LIFEDRIVE_WORKDIR || "/home/pi/demo";
const KEY_FILE = process.env.LIFEDRIVE_KEY_FILE;
function readStateFile(filename) {
  try { return fs.readFileSync(filename, "utf8").trim(); } catch (_) { return ""; }
}
const DRIVE_MID = process.env.LIFEDRIVE_DRIVE_MID || readStateFile(process.env.LIFEDRIVE_DRIVE_STATE || path.join(LEITHER_WORKDIR, "lifeDrive.drivemid"));
const APP_ID = process.env.LIFEDRIVE_APP_ID || readStateFile(process.env.LIFEDRIVE_PUBLICATION_STATE || path.join(LEITHER_WORKDIR, "lifeDrive.appid"));
const DRIVE_WORK_ROOT = "/appDrive";
const MAX_UPLOAD_SIZE = Number(process.env.LIFEDRIVE_MAX_UPLOAD_SIZE || Number.MAX_SAFE_INTEGER);
const VALID_KINDS = new Set(["image", "video", "audio", "pdf", "file"]);

if (!DRIVE_MID) {
  throw new Error("LIFEDRIVE_DRIVE_MID is required");
}
if (!APP_ID) {
  throw new Error("LIFEDRIVE_APP_ID is required");
}

let mutationQueue = Promise.resolve();

function serializeMutation(operation) {
  const result = mutationQueue.then(operation, operation);
  mutationQueue = result.catch(() => undefined);
  return result;
}

function corsHeaders() {
  return {
    "Access-Control-Allow-Origin": "*",
    "Access-Control-Allow-Methods": "GET, PUT, OPTIONS",
    "Access-Control-Allow-Headers": "Content-Type, X-LifeDrive-Sid",
    "Access-Control-Allow-Private-Network": "true",
    "Access-Control-Max-Age": "86400",
    "Cache-Control": "no-store",
  };
}

function sendJson(res, status, body, extraHeaders = {}) {
  const data = Buffer.from(JSON.stringify(body));
  res.writeHead(status, {
    ...corsHeaders(),
    ...extraHeaders,
    "Content-Type": "application/json; charset=utf-8",
    "Content-Length": data.length,
  });
  res.end(data);
}

function cleanName(value) {
  if (typeof value !== "string") return "";
  const name = value.trim().slice(0, 255);
  if (!name || name === "." || name === ".." || name === ".lifedrive-trash") return "";
  if (name.includes("/") || name.includes("\\") || name.includes("\0")) return "";
  return name;
}

function normalizeParent(value) {
  if (!value || value === "root" || value === "/") return "/";
  if (typeof value !== "string" || value.includes("\\") || value.includes("\0")) throw new Error("invalid parent path");
  const parts = value.split("/").filter(Boolean);
  if (parts[0] === ".lifedrive-trash" || parts.some((part) => part === "." || part === "..")) {
    throw new Error("invalid parent path");
  }
  return `/${parts.join("/")}`;
}

function joinDrivePath(parent, name) {
  return `${parent === "/" ? "" : parent}/${name}`;
}

function workPath(targetPath) {
  return `${DRIVE_WORK_ROOT}${targetPath}`;
}

function extractCid(output) {
  const matches = String(output || "").match(/(?:Qm[a-zA-Z0-9]{44}|baf[a-z0-9]{40,})/g);
  return matches && matches.length ? matches[matches.length - 1] : "";
}

async function runLeither(args, timeout = 10 * 60 * 1000) {
  const identityArgs = KEY_FILE ? ["-k", KEY_FILE] : [];
  const result = await execFileAsync(LEITHER_PATH, [...args, ...identityArgs], {
    cwd: LEITHER_WORKDIR,
    encoding: "utf8",
    maxBuffer: 16 * 1024 * 1024,
    timeout,
  });
  return `${result.stdout || ""}\n${result.stderr || ""}`;
}

const authorizeSid = createSidAuthorizer({ appId: APP_ID, runLeither, randomUUID: () => crypto.randomUUID() });

async function fileExists(target) {
  try {
    await runLeither(["files", "stat", target], 30000);
    return true;
  } catch (_) {
    return false;
  }
}

async function ensureParentDirectories(parent) {
  if (parent === "/") return;
  const parts = parent.split("/").filter(Boolean);
  let current = DRIVE_WORK_ROOT;
  for (const part of parts) {
    current += `/${part}`;
    if (!(await fileExists(current))) {
      await runLeither(["files", "mkdir", current, "--flush=false"], 30000);
    }
  }
}

async function importIntoDrive(tempPath, targetPath) {
  const destination = workPath(targetPath);
  if (await fileExists(destination)) {
    const error = new Error("A file with that name already exists");
    error.code = "FILE_EXISTS";
    throw error;
  }

  const parent = targetPath.slice(0, targetPath.lastIndexOf("/")) || "/";
  await ensureParentDirectories(parent);

  const ipfsStarted = Date.now();
  const addOutput = await runLeither(["ipfs", "add", tempPath], 6 * 60 * 60 * 1000);
  const cid = extractCid(addOutput);
  if (!cid) throw new Error("Leither did not return a content ID");
  const ipfsMs = Date.now() - ipfsStarted;

  let attached = false;
  const commitStarted = Date.now();
  try {
    await runLeither(["files", "cp", cid, destination, "--flush=false"], 10 * 60 * 1000);
    attached = true;
    const flushOutput = await runLeither(["files", "flush", DRIVE_WORK_ROOT], 10 * 60 * 1000);
    const rootCid = extractCid(flushOutput);
    if (!rootCid) throw new Error("Leither did not return the drive root content ID");
    await runLeither(["mimei", "setcid", "--mid", DRIVE_MID, rootCid, "--memo", "LifeDrive streamed upload"], 10 * 60 * 1000);
    return { cid, rootCid, ipfsMs, commitMs: Date.now() - commitStarted };
  } catch (error) {
    if (attached) {
      try {
        await runLeither(["files", "rm", destination, "--flush=false"], 30000);
        await runLeither(["files", "flush", DRIVE_WORK_ROOT], 30000);
      } catch (_) {
        // The committed File MiMei still points to the previous root.
      }
    }
    throw error;
  }
}

function uploadLimiter(expectedSize) {
  let received = 0;
  const limiter = new Transform({
    transform(chunk, _encoding, callback) {
      received += chunk.length;
      if (received > expectedSize) {
        callback(new Error("upload exceeds declared size"));
        return;
      }
      callback(null, chunk);
    },
  });
  limiter.receivedSize = () => received;
  return limiter;
}

async function receiveUpload(req, res, url) {
  if (!(await authorizeSid(req.headers["x-lifedrive-sid"]))) {
    sendJson(res, 403, { success: false, error: { code: "lifedrive.security.permission_denied" } });
    return;
  }

  const name = cleanName(url.searchParams.get("name"));
  const parentPath = normalizeParent(url.searchParams.get("parent_path"));
  const declaredSize = Number(url.searchParams.get("size"));
  const contentLength = Number(req.headers["content-length"]);
  const mimeType = (url.searchParams.get("mime_type") || "application/octet-stream").slice(0, 128);
  const requestedKind = url.searchParams.get("kind") || "file";
  const kind = VALID_KINDS.has(requestedKind) ? requestedKind : "file";

  if (!name || !Number.isSafeInteger(declaredSize) || declaredSize < 0 || declaredSize > MAX_UPLOAD_SIZE) {
    sendJson(res, 400, { success: false, error: { code: "lifedrive.request.invalid_upload" } });
    return;
  }
  if (!Number.isSafeInteger(contentLength) || contentLength !== declaredSize) {
    sendJson(res, 400, { success: false, error: { code: "lifedrive.upload.size_mismatch" } });
    return;
  }

  const started = Date.now();
  const targetPath = joinDrivePath(parentPath, name);
  const tempPath = path.join(os.tmpdir(), `lifedrive-${crypto.randomUUID()}.upload`);
  const limiter = uploadLimiter(declaredSize);

  try {
    req.socket.setNoDelay(true);
    req.socket.setKeepAlive(true, 60000);
    await pipeline(req, limiter, fs.createWriteStream(tempPath, { flags: "wx", mode: 0o600 }));
    if (limiter.receivedSize() !== declaredSize) throw new Error("upload size mismatch");
    const receiveMs = Date.now() - started;
    const imported = await serializeMutation(() => importIntoDrive(tempPath, targetPath));
    const now = new Date().toISOString();
    const timing = {
      receive_ms: receiveMs,
      ipfs_ms: imported.ipfsMs,
      commit_ms: imported.commitMs,
      total_ms: Date.now() - started,
    };
    const objectLogId = crypto.createHash("sha256").update(targetPath).digest("hex").slice(0, 12);
    console.log(`[LifeDriveStream] stored object=${objectLogId} cid=${imported.cid} bytes=${declaredSize} receive_ms=${timing.receive_ms} ipfs_ms=${timing.ipfs_ms} commit_ms=${timing.commit_ms} total_ms=${timing.total_ms}`);
    sendJson(res, 201, {
      success: true,
      data: {
        object: {
          object_id: targetPath,
          path: targetPath,
          kind,
          display_name: name,
          parent_id: parentPath === "/" ? "root" : parentPath,
          parent_path: parentPath === "/" ? "root" : parentPath,
          media_type: mimeType,
          plaintext_size: declaredSize,
          content_id: imported.cid,
          created_at: now,
          modified_at: now,
        },
        timing,
      },
    });
  } catch (error) {
    const status = error && error.code === "FILE_EXISTS" ? 409 : 500;
    const objectLogId = crypto.createHash("sha256").update(targetPath).digest("hex").slice(0, 12);
    console.error(`[LifeDriveStream] upload failed object=${objectLogId} code=${status === 409 ? "FILE_EXISTS" : "UPLOAD_FAILED"}`);
    sendJson(res, status, {
      success: false,
      error: { code: status === 409 ? "lifedrive.file.already_exists" : "lifedrive.upload.stream_failed" },
    });
  } finally {
    try { await fs.promises.unlink(tempPath); } catch (_) {}
  }
}

const server = http.createServer(async (req, res) => {
  try {
    const url = new URL(req.url || "/", `http://${req.headers.host || "localhost"}`);
    if (req.method === "OPTIONS") {
      res.writeHead(204, corsHeaders());
      res.end();
      return;
    }
    if (req.method === "GET" && url.pathname === "/health") {
      sendJson(res, 200, {
        success: true,
        data: { service: "LifeDriveStreamServer", status: "ready", storage_type: "file", drive_mid: DRIVE_MID },
      });
      return;
    }
    if (req.method === "PUT" && url.pathname === "/upload") {
      await receiveUpload(req, res, url);
      return;
    }
    sendJson(res, 404, { success: false, error: { code: "lifedrive.route.not_found" } });
  } catch (error) {
    console.error("[LifeDriveStream] request failed code=INVALID_REQUEST");
    if (!res.headersSent) sendJson(res, 400, { success: false, error: { code: "lifedrive.request.invalid" } });
    else res.destroy();
  }
});

server.requestTimeout = 6 * 60 * 60 * 1000;
server.headersTimeout = 6 * 60 * 60 * 1000 + 1000;
server.listen(PORT, HOST, () => {
  console.log(`[LifeDriveStream] listening on http://${HOST}:${PORT}`);
});

process.on("SIGTERM", () => server.close(() => process.exit(0)));
process.on("SIGINT", () => server.close(() => process.exit(0)));
