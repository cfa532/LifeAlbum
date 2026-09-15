import hprose from "hprose-html5";
import { LIFEDRIVE_APP_ID, LIFEDRIVE_APP_VERSION, LEITHER_NODE_URL, nodeUrl, useNode, requireLeitherRuntime } from "./leitherRuntime";
import { householdCall, householdFile } from "./householdClient";
import { sha256 } from "@noble/hashes/sha2.js";

const API_VERSION = "v1";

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

export type StorageSettings = {
  storage_max: string;
  storage_max_bytes: number;
  storage_max_gb: number;
  used_bytes?: number;
  object_count?: number;
  usage_available: boolean;
  restart_required: boolean;
  data_distribution: "private-local";
  published: false;
  provider_advertised: false;
};

export type OwnerProfile = {
  version: number;
  mid: string;
  display_name: string;
  bio: string;
  avatar_cid?: string;
  avatar_media_type?: string;
  updated_at: string;
};

type Envelope<T> = {
  success: boolean;
  data?: T;
  error?: { code?: string; retryable?: boolean; details?: unknown };
};

export { LEITHER_NODE_URL, nodeUrl, useNode };

let rpcClient: ReturnType<typeof hprose.Client.create> | null = null;
let uploadRpcClient: ReturnType<typeof hprose.Client.create> | null = null;

// The node is not known until an identity is paired, and these clients are
// memoized -- so anything that talked to the node before pairing would pin the
// page's own origin, which for a shared client is a static host with no Leither
// behind it. Each client records the node it was built for and is rebuilt when
// that changes.
let clientNodeUrl = "";

// A node answers cross-origin with `Access-Control-Allow-Origin: *`, and a
// browser refuses a wildcard on any request that carries credentials. hprose
// sets `xhr.withCredentials = "true"` on every CORS request and offers no way
// to turn it off -- see hprose-html5.src.js:5526 -- so every call to the node
// died in preflight after reaching it perfectly well.
//
// Nothing in LifeDrive rides on credentials: a session is a sid in the payload
// and never a cookie, and the node sets none. So the flag is refused at the one
// place that can refuse it, the XHR itself. Installed once, before any client is
// built.
let credentialsDisabled = false;
function refuseCredentials() {
  if (credentialsDisabled || typeof XMLHttpRequest === "undefined") return;
  credentialsDisabled = true;
  Object.defineProperty(XMLHttpRequest.prototype, "withCredentials", {
    configurable: true,
    get() { return false; },
    set() { /* a wildcard origin cannot be combined with credentials */ },
  });
}

function withoutCredentials<T>(created: T): T {
  return created;
}

function refreshClientsForNode() {
  refuseCredentials();
  const current = nodeUrl();
  if (current === clientNodeUrl) return;
  clientNodeUrl = current;
  rpcClient = null;
  uploadRpcClient = null;
}

function client() {
  requireLeitherRuntime();
  refreshClientsForNode();
  if (!rpcClient) {
    rpcClient = withoutCredentials(hprose.Client.create(`${nodeUrl()}/webapi/`, ["RunMApp"]));
    rpcClient.timeout = 45000;
  }
  return rpcClient;
}

function uploadClient() {
  requireLeitherRuntime();
  refreshClientsForNode();
  if (!uploadRpcClient) {
    uploadRpcClient = withoutCredentials(hprose.Client.create(`${nodeUrl()}/webapi/`, ["RunMApp"]));
    uploadRpcClient.timeout = 10 * 60 * 1000;
  }
  return uploadRpcClient;
}

// crypto.randomUUID and crypto.subtle are secure-context APIs: on a plain
// http:// origin they are undefined, and calling one throws before a request
// ever leaves the page. This client is meant to run exactly there -- a node
// has no certificate, and an HTTPS page could only reach it through a gateway
// carrying every byte -- so neither may appear on any path the page uses.
// getRandomValues is available on an insecure origin; @noble/hashes gives the
// digest that crypto.subtle would have.
export function randomId(bytes = 16) {
  const values = crypto.getRandomValues(new Uint8Array(bytes));
  return [...values].map(value => value.toString(16).padStart(2, "0")).join("");
}

function requestId() {
  return `web_${Date.now()}_${randomId(8)}`;
}

// A browser signs in only by being approved from the phone, so it holds no
// Leither sid. Every drive entry runs through that pairing instead: the
// household identity service checks this browser's own device key and runs the
// same MApp entry on the paired user's drive. See householdClient.ts.
//
// This replaced a sid obtained by importing an identity file or scanning a
// phone-signed passport. Both needed the browser to talk to Leither as the
// owner, and the identity file needed a secure origin for WebCrypto -- which a
// node cannot offer without routing every byte through a gateway.
async function run<T>(entry: string, values: Record<string, unknown> = {}, args: unknown[] = []): Promise<T> {
  const fields: Record<string, string> = {};
  for (const [key, value] of Object.entries(values)) fields[key] = String(value);
  const chunk = args[0] instanceof Uint8Array ? args[0] : undefined;
  return householdCall<T>(entry, fields, chunk);
}

// Public entries carry no session. A share visitor has no device identity at
// all, so runPublic must not touch the pairing.
export async function runPublic<T>(entry: string, values: Record<string, unknown> = {}): Promise<T> {
  requireLeitherRuntime();
  const request = {
    aid: LIFEDRIVE_APP_ID,
    ver: LIFEDRIVE_APP_VERSION,
    api_version: API_VERSION,
    request_id: requestId(),
    ...values,
  };
  const envelope = (await client().RunMApp(entry, request, [])) as Envelope<T>;
  if (!envelope || envelope.success !== true || envelope.data === undefined) {
    throw new Error(envelope?.error?.code || "lifedrive.remote.unavailable");
  }
  return envelope.data;
}

export type ShareRecordRemote = {
  token: string; path: string; kind: string; created_at: string; expires_at: string;
  max_viewers: number; viewers_used: number; exhausted?: boolean; password_protected?: boolean;
  max_bytes?: number;
};

// The MApp interpreter has no crypto/sha256, so the share password is digested
// here and the node only ever compares digests. Salting with the share's own
// token keeps one password from producing the same hash on two links.
//
// Hashed with @noble/hashes rather than crypto.subtle, which does not exist on
// an insecure origin -- a share password would otherwise fail on exactly the
// HTTP deployments this client now supports.
export function sharePasswordDigest(token: string, password: string) {
  const digest = sha256(new TextEncoder().encode(`${token}:${password}`));
  return [...digest].map(byte => byte.toString(16).padStart(2, "0")).join("");
}

function freshToken() {
  const bytes = crypto.getRandomValues(new Uint8Array(24));
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

// The viewer token identifies this browser to the share counter. It is stored
// per origin, so the limit counts distinct browsers rather than distinct people:
// a private window or cleared site data starts a new one.
export function viewerToken() {
  const key = "lifedrive.share-viewer.v1";
  try {
    const existing = localStorage.getItem(key);
    if (existing) return existing;
    const created = freshToken();
    localStorage.setItem(key, created);
    return created;
  } catch {
    return freshToken();
  }
}

export async function createShareOnLeither(path: string, kind: string, expiresAt: string, maxViewers: number, password = "", maxBytes = 0) {
  const token = freshToken();
  return run<{ share: ShareRecordRemote }>("share_create", {
    token, path, kind, expires_at: expiresAt, max_viewers: String(maxViewers),
    password_hash: password ? await sharePasswordDigest(token, password) : "",
    max_bytes: String(maxBytes),
  });
}

export async function listSharesOnLeither() {
  return run<{ shares: ShareRecordRemote[] }>("share_list");
}

export async function revokeShareOnLeither(token: string) {
  return run<{ token: string; revoked: boolean }>("share_revoke", { token });
}

export async function openShare(token: string, password = "") {
  return runPublic<{ share: ShareRecordRemote; share_mid: string; name: string }>(
    "share_open", {
      token, viewer: viewerToken(),
      password_hash: password ? await sharePasswordDigest(token, password) : "",
    });
}

// Each share has its own MiMei holding just the published item, so the drive MID
// never appears in a link and truncating the URL reveals only that share.
export function shareContentUrl(shareMid: string, name: string) {
  return `${nodeUrl()}/mm/${encodeURIComponent(shareMid)}:last/${encodeURIComponent(name)}`;
}

export async function getLeitherHealth() {
  return run<{ service: string; status: string; storage_authority: string; server_version?: string; node_id?: string }>("health");
}

export async function getStorageSettings() {
  return run<StorageSettings>("storage_get");
}

export async function setStorageMax(storageMaxGb: string) {
  return run<StorageSettings>("storage_set_limit", { storage_max_gb: storageMaxGb });
}

export async function getOwnerProfile() {
  return run<{ drive_mid: string; profile_mid: string; exists: boolean; profile: OwnerProfile }>("profile_get");
}

export async function setOwnerProfile(profile: {
  displayName: string;
  bio: string;
  avatarAction: "keep" | "remove";
}) {
  const result = await run<{ drive_mid: string; profile_mid: string; version: string; profile: OwnerProfile }>("profile_set", {
    display_name: profile.displayName,
    bio: profile.bio,
    avatar_action: profile.avatarAction,
  });
  return result.profile;
}

export async function uploadProfileAvatar(file: File, profile: { displayName: string; bio: string }): Promise<OwnerProfile> {
  requireLeitherRuntime();
  const chunkSize = 256 * 1024;
  let uploadId = "";
  let offset = 0;
  // Marks the staging MiMei the avatar is written into, as for file uploads.
  const uploadToken = freshToken();
  try {
    while (offset < file.size) {
      const bytes = new Uint8Array(await file.slice(offset, Math.min(file.size, offset + chunkSize)).arrayBuffer());
      const written = await run<{ upload_id: string; next_offset: number }>("profile_avatar_upload", {
        upload_id: uploadId,
        upload_token: uploadToken,
        offset: String(offset),
      }, [bytes]);
      uploadId = written.upload_id;
      const nextOffset = Number(written.next_offset);
      if (!uploadId || !Number.isSafeInteger(nextOffset) || nextOffset <= offset || nextOffset > file.size) {
        throw new Error("lifedrive.upload.invalid_offset");
      }
      offset = nextOffset;
    }
    if (!uploadId) throw new Error("lifedrive.profile.avatar_upload_failed");
    const completed = await run<{ cid: string; media_type: string; profile: OwnerProfile }>("profile_avatar_upload", {
      upload_id: uploadId,
      finished: "true",
      size: String(file.size),
      mime_type: file.type,
      display_name: profile.displayName,
      bio: profile.bio,
    });
    if (!completed.cid || !completed.profile) throw new Error("lifedrive.profile.avatar_upload_failed");
    return completed.profile;
  } catch (error) {
    if (uploadId) {
      try { await run("profile_avatar_abort", { upload_id: uploadId }); } catch { /* best-effort cleanup */ }
    }
    throw error;
  }
}

export async function listLeitherObjects(path = "/", options: { recursive?: boolean; foldersOnly?: boolean } = {}) {
  const result = await run<{ objects: RemoteObject[]; truncated?: boolean }>("drive_list", {
    path, recursive: String(options.recursive ?? false), folders_only: String(options.foldersOnly ?? false),
  });
  return { objects: Array.isArray(result.objects) ? result.objects : [], truncated: result.truncated === true };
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
  const begun = await run<{
    upload_id: string;
    scratch_mid: string;
    target_path: string;
    chunk_size: number;
    min_chunk_size?: number;
    max_chunk_size?: number;
  }>("upload_begin", {
    parent_path: item.parentPath,
    name: file.name,
    size: String(file.size),
    // Marks the staging MiMei this upload writes into, so two uploads running
    // at once cannot share one.
    upload_token: freshToken(),
  });
  const uploadId = begun.upload_id;
  const scratchMid = begun.scratch_mid;
  const minChunkSize = Math.max(
    64 * 1024,
    Math.min(1 * 1024 * 1024, Math.floor(Number(begun.min_chunk_size) || 256 * 1024)),
  );
  const maxChunkSize = Math.max(
    minChunkSize,
    Math.min(4 * 1024 * 1024, Math.floor(Number(begun.max_chunk_size) || 4 * 1024 * 1024)),
  );
  let chunkSize = Math.max(
    minChunkSize,
    Math.min(maxChunkSize, Math.floor(Number(begun.chunk_size) || 1 * 1024 * 1024)),
  );
  let offset = 0;
  onProgress?.(1);
  try {
    while (offset < file.size) {
      const bytes = new Uint8Array(await file.slice(offset, Math.min(file.size, offset + chunkSize)).arrayBuffer());
      const chunkStartedAt = performance.now();
      const written = await run<{ next_offset: number }>("upload_write", {
        upload_id: uploadId,
        offset: String(offset),
      }, [bytes]);
      const nextOffset = Number(written.next_offset);
      if (!Number.isSafeInteger(nextOffset) || nextOffset <= offset || nextOffset > file.size) {
        throw new Error("lifedrive.upload.invalid_offset");
      }
      offset = nextOffset;
      const chunkDuration = performance.now() - chunkStartedAt;
      if (bytes.byteLength === chunkSize && chunkDuration < 500) {
        chunkSize = Math.min(maxChunkSize, chunkSize * 2);
      } else if (chunkDuration > 3000) {
        chunkSize = Math.max(minChunkSize, Math.floor(chunkSize / 2));
      }
      onProgress?.(Math.max(2, Math.min(95, Math.round((offset / Math.max(1, file.size)) * 95))));
    }
    const completed = await run<{ object: RemoteObject }>("upload_complete", {
      upload_id: uploadId,
      scratch_mid: scratchMid,
      target_path: begun.target_path,
      size: String(file.size),
      mime_type: file.type || "application/octet-stream",
      kind: item.kind,
    });
    onProgress?.(100);
    return completed.object;
  } catch (error) {
    try { await run("upload_abort", { upload_id: uploadId, scratch_mid: scratchMid }); } catch { /* best-effort cleanup */ }
    throw error;
  }
}

// Uploading over a link is the mirror of uploadToLeither for a visitor: no
// session exists, so every call re-presents the token, the password digest and
// this browser's viewer token. The destination folder lives on the record --
// the uploader supplies only a filename.
export async function uploadOverLink(
  file: File,
  token: string,
  password: string,
  onProgress?: (progress: number) => void,
): Promise<{ display_name: string; plaintext_size: number; uploads_used: number; max_uploads: number; held_for_owner?: boolean }> {
  requireLeitherRuntime();
  const credentials = {
    token, viewer: viewerToken(),
    password_hash: await sharePasswordDigest(token, password),
  };
  const call = async <T>(entry: string, values: Record<string, unknown>, args: unknown[] = []) => {
    const request = {
      aid: LIFEDRIVE_APP_ID, ver: LIFEDRIVE_APP_VERSION, api_version: API_VERSION,
      request_id: requestId(), ...credentials, ...values,
    };
    const envelope = (await uploadClient().RunMApp(entry, request, args)) as Envelope<T>;
    if (!envelope || envelope.success !== true || envelope.data === undefined) {
      throw new Error(envelope?.error?.code || "lifedrive.remote.unavailable");
    }
    return envelope.data;
  };
  const begun = await call<{ upload_id: string; chunk_size: number; min_chunk_size?: number; max_chunk_size?: number }>(
    "link_upload_begin", { name: file.name, size: String(file.size) });
  const uploadId = begun.upload_id;
  const minChunkSize = Math.max(64 * 1024, Math.min(1024 * 1024, Math.floor(Number(begun.min_chunk_size) || 256 * 1024)));
  const maxChunkSize = Math.max(minChunkSize, Math.min(4 * 1024 * 1024, Math.floor(Number(begun.max_chunk_size) || 4 * 1024 * 1024)));
  let chunkSize = Math.max(minChunkSize, Math.min(maxChunkSize, Math.floor(Number(begun.chunk_size) || 1024 * 1024)));
  let offset = 0;
  onProgress?.(1);
  // An interrupted transfer must release the node's temp file, exactly as
  // uploadToLeither does: nothing else closes a transfer that never completes.
  try {
    while (offset < file.size) {
      const bytes = new Uint8Array(await file.slice(offset, Math.min(file.size, offset + chunkSize)).arrayBuffer());
      const startedAt = performance.now();
      const written = await call<{ next_offset: number }>("link_upload_write", {
        upload_id: uploadId, offset: String(offset),
      }, [bytes]);
      const nextOffset = Number(written.next_offset);
      if (!Number.isSafeInteger(nextOffset) || nextOffset <= offset || nextOffset > file.size) {
        throw new Error("lifedrive.upload.invalid_offset");
      }
      offset = nextOffset;
      const duration = performance.now() - startedAt;
      if (bytes.byteLength === chunkSize && duration < 500) chunkSize = Math.min(maxChunkSize, chunkSize * 2);
      else if (duration > 3000) chunkSize = Math.max(minChunkSize, Math.floor(chunkSize / 2));
      onProgress?.(Math.max(2, Math.min(95, Math.round((offset / Math.max(1, file.size)) * 95))));
    }
    const stored = await call<{ display_name: string; plaintext_size: number; uploads_used: number; max_uploads: number; held_for_owner?: boolean }>(
      "link_upload_complete", { upload_id: uploadId, name: file.name, size: String(file.size) });
    onProgress?.(100);
    return stored;
  } catch (error) {
    try { await call("link_upload_abort", { upload_id: uploadId }); } catch { /* best-effort cleanup */ }
    throw error;
  }
}

export type PendingDelivery = {
  pending_path: string; token: string; display_name: string; kind: string;
  plaintext_size: number; media_type: string; destination: string;
};

// What an anonymous sender delivered and nobody has agreed to yet.
//
// An upload link is the one write path open to someone with no device key, so a
// delivery waits in the drive's holding area until the owner accepts it. See
// pending_entries.go.
export async function listPendingDeliveries() {
  const result = await run<{ deliveries: PendingDelivery[] }>("pending_list");
  return Array.isArray(result.deliveries) ? result.deliveries : [];
}

// destinationParent overrides the folder the link named, which is the only way
// to accept a delivery whose link has since been revoked or expired.
export async function acceptPendingDelivery(pendingPath: string, destinationParent = "") {
  return run<{ destination_path: string; accepted: boolean }>("pending_accept", {
    pending_path: pendingPath, destination_parent: destinationParent,
  });
}

export async function rejectPendingDelivery(pendingPath: string) {
  return run<{ rejected: boolean }>("pending_reject", { pending_path: pendingPath });
}

// changed reports whether the drive gained the folder. It is false when the
// folder was already there, which is worth telling the owner apart from having
// just made it.
export async function createFolderOnLeither(name: string, parentPath: string): Promise<{ object: RemoteObject; changed: boolean }> {
  const created = await run<{ object: RemoteObject; changed?: boolean }>("folder_create", {
    name,
    parent_path: parentPath,
  });
  return { object: created.object, changed: created.changed !== false };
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

// A paired user's drive is private, so its bytes are not readable over /mm/.
// They come through a short-lived ticket the identity service checks on every
// chunk.
export async function readFromLeither(object: RemoteObject): Promise<Blob> {
  const response = await fetch(await householdFile(object.path), { credentials: "omit" });
  if (!response.ok) throw new Error(`lifedrive.file.read_failed:${response.status}`);
  const blob = await response.blob();
  if (blob.size !== object.plaintext_size) throw new Error("lifedrive.file.incomplete_read");
  return object.media_type ? blob.slice(0, blob.size, object.media_type) : blob;
}
