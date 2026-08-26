import hprose from "hprose-html5";
import { LIFEDRIVE_APP_ID, LEITHER_NODE_URL, LIFEDRIVE_STREAM_URL, requireLeitherRuntime } from "./leitherRuntime";
import { isAuthenticationError, normalizeLoginReply, readOwnerSession, removeOwnerSession, type OwnerSession, writeOwnerSession } from "./ownerAuth";

const API_VERSION = "v1";
const MAX_READ_CHUNK = 524288;

export type RemoteObject = {
  object_id: string;
  path: string;
  kind: string;
  display_name: string;
  parent_id: string;
  parent_path: string;
  media_type: string;
  plaintext_size: number;
  created_at: string | null;
  modified_at: string | null;
  content_id?: string;
  original_path?: string;
  trash_path?: string;
};

type Envelope<T> = {
  success: boolean;
  data?: T;
  error?: { code?: string; retryable?: boolean; details?: unknown };
};

export { LEITHER_NODE_URL, LIFEDRIVE_STREAM_URL };

let rpcClient: ReturnType<typeof hprose.Client.create> | null = null;
let ownerSession: OwnerSession | null = null;

function client() {
  requireLeitherRuntime();
  if (!rpcClient) {
    rpcClient = hprose.Client.create(`${LEITHER_NODE_URL}/webapi/`, ["RunMApp", "Login", "Logout"]);
    rpcClient.timeout = 45000;
  }
  return rpcClient;
}

function requestId() {
  return `web_${Date.now()}_${crypto.randomUUID()}`;
}

async function run<T>(entry: string, values: Record<string, unknown> = {}, args: unknown[] = []): Promise<T> {
  const session = getOwnerSession();
  if (!session) throw new Error("lifedrive.auth.required");
  const request = {
    aid: LIFEDRIVE_APP_ID,
    ver: "last",
    api_version: API_VERSION,
    request_id: requestId(),
    sid: session.sid,
    ...values,
  };
  const envelope = (await client().RunMApp(entry, request, args)) as Envelope<T>;
  if (!envelope || envelope.success !== true || envelope.data === undefined) {
    const details = envelope?.error?.details as { stage?: string } | undefined;
    const code = envelope?.error?.code || "lifedrive.remote.unavailable";
    if (isAuthenticationError(code)) clearOwnerSession();
    throw new Error([code, details?.stage].filter(Boolean).join(" · "));
  }
  return envelope.data;
}

export function getOwnerSession() {
  if (!ownerSession) ownerSession = readOwnerSession();
  return ownerSession;
}

export function clearOwnerSession() {
  ownerSession = null;
  removeOwnerSession();
}

export async function loginOwner(username: string, password: string) {
  requireLeitherRuntime();
  const reply = await client().Login(username.trim(), password);
  const session = normalizeLoginReply(reply, username);
  ownerSession = session;
  writeOwnerSession(session);
  return session;
}

export async function logoutOwner() {
  const session = getOwnerSession();
  clearOwnerSession();
  if (!session) return;
  try { await client().Logout(session.sid, "LifeDrive owner logout"); } catch { /* local session is already cleared */ }
}

export async function validateOwnerSession() {
  const result = await run<{ allowed: boolean; uid?: string }>("access_check", {
    action: "view",
    resource_kind: "drive",
    resource_id: "lifeDrive",
  });
  if (!result.allowed) {
    clearOwnerSession();
    throw new Error("lifedrive.auth.not_owner");
  }
  return result;
}

export async function getLeitherHealth() {
  return run<{ service: string; status: string; storage_authority: string }>("health");
}

export async function listLeitherObjects() {
  const result = await run<{ objects: RemoteObject[] }>("drive_list");
  return Array.isArray(result.objects) ? result.objects : [];
}

export async function listLeitherTrash() {
  const result = await run<{ objects: RemoteObject[] }>("trash_list");
  return Array.isArray(result.objects) ? result.objects : [];
}

export async function uploadToLeither(
  file: File,
  item: { parentPath: string; kind: string },
  onProgress?: (progress: number) => void,
): Promise<RemoteObject> {
  requireLeitherRuntime();
  const query = new URLSearchParams({
    parent_path: item.parentPath,
    name: file.name,
    size: String(file.size),
    mime_type: file.type || "application/octet-stream",
    kind: item.kind,
  });

  const envelope = await new Promise<Envelope<{ object: RemoteObject }>>((resolve, reject) => {
    const xhr = new XMLHttpRequest();
    xhr.open("PUT", `${LIFEDRIVE_STREAM_URL}/upload?${query.toString()}`);
    xhr.timeout = 30 * 60 * 1000;
    xhr.setRequestHeader("Content-Type", file.type || "application/octet-stream");
    const session = getOwnerSession();
    if (!session) return reject(new Error("lifedrive.auth.required"));
    xhr.setRequestHeader("X-LifeDrive-Sid", session.sid);
    xhr.upload.addEventListener("progress", (event) => {
      if (!event.lengthComputable) return;
      onProgress?.(Math.max(1, Math.round((event.loaded / Math.max(1, event.total)) * 95)));
    });
    xhr.addEventListener("load", () => {
      let response: Envelope<{ object: RemoteObject }> | null = null;
      try { response = JSON.parse(xhr.responseText) as Envelope<{ object: RemoteObject }>; } catch { /* handled below */ }
      if (xhr.status >= 200 && xhr.status < 300 && response) resolve(response);
      else reject(new Error(response?.error?.code || `lifedrive.upload.http_${xhr.status}`));
    });
    xhr.addEventListener("error", () => reject(new Error("lifedrive.upload.stream_unavailable")));
    xhr.addEventListener("timeout", () => reject(new Error("lifedrive.upload.timeout")));
    xhr.send(file);
  });

  if (!envelope.success || !envelope.data?.object) {
    throw new Error(envelope.error?.code || "lifedrive.upload.stream_failed");
  }
  onProgress?.(100);
  return envelope.data.object;
}

export async function createFolderOnLeither(name: string, parentPath: string): Promise<RemoteObject> {
  const created = await run<{ object: RemoteObject }>("folder_create", {
    name,
    parent_path: parentPath,
  });
  return created.object;
}

export async function moveOnLeither(sourcePath: string, destinationParent: string, name: string) {
  return run<{ source_path: string; destination_path: string; changed: boolean }>("object_move", {
    source_path: sourcePath,
    destination_parent: destinationParent,
    name,
  });
}

export async function copyOnLeither(sourcePath: string, destinationParent: string, name: string) {
  return run<{ source_path: string; destination_path: string }>("object_copy", {
    source_path: sourcePath,
    destination_parent: destinationParent,
    name,
  });
}

export async function trashOnLeither(path: string) {
  return run<{ original_path: string; trash_path: string }>("object_trash", { path });
}

export async function restoreOnLeither(trashPath: string, destinationParent: string, name: string) {
  return run<{ original_path: string; destination_path: string }>("trash_restore", {
    trash_path: trashPath,
    destination_parent: destinationParent,
    name,
  });
}

export async function purgeOnLeither(trashPath: string) {
  return run<{ trash_path: string; purged: boolean }>("object_purge", { trash_path: trashPath });
}

function bytesOf(value: unknown): Uint8Array {
  if (value instanceof Uint8Array) return value;
  if (value instanceof ArrayBuffer) return new Uint8Array(value);
  if (Array.isArray(value)) return Uint8Array.from(value as number[]);
  if (typeof value === "string") return new TextEncoder().encode(value);
  if (value && typeof value === "object" && "buffer" in value) {
    const candidate = value as { buffer: ArrayBuffer; byteOffset?: number; byteLength?: number };
    return new Uint8Array(candidate.buffer, candidate.byteOffset || 0, candidate.byteLength);
  }
  throw new Error("lifedrive.file.invalid_bytes");
}

export async function readFromLeither(object: RemoteObject): Promise<Blob> {
  const parts: Uint8Array[] = [];
  let offset = 0;
  while (offset < object.plaintext_size) {
    const result = await run<{ bytes: unknown; count: number; eof: boolean }>("file_read", {
      path: object.path,
      start: offset,
      count: Math.min(MAX_READ_CHUNK, object.plaintext_size - offset),
    });
    const bytes = bytesOf(result.bytes);
    if (!bytes.byteLength) throw new Error("lifedrive.file.empty_range");
    parts.push(bytes);
    offset += bytes.byteLength;
    if (result.eof) break;
  }
  if (offset !== object.plaintext_size) throw new Error("lifedrive.file.incomplete_read");
  return new Blob(parts.map(part => part.slice().buffer), { type: object.media_type || "application/octet-stream" });
}
