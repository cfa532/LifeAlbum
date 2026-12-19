import { mediaResponseBlob, type DownloadProgress } from "./mediaDownload";
import { nodeCallPriority, withNodeCall } from "./nodeCallQueue";
import { t } from "./i18n";
import { NodeTransportError, nodeResponded, nodeRequest } from "./nodeConnection";
import hprose from "hprose-html5";
import { isPublicShareGateway, LIFEDRIVE_APP_ID, LIFEDRIVE_APP_VERSION, LEITHER_NODE_URL, locateNode, nodeUrl, relayDownloadUrl, useNode, requireLeitherRuntime } from "./leitherRuntime";
import { householdCall, householdFile, householdGeneration, householdScope, ContentChanged } from "./householdClient";
import { sha256 } from "@noble/hashes/sha2.js";
import { parseNodeThumbnail, requestThumbnail, type NodeThumbnail } from "./thumbnails";

const API_VERSION = "v1";

export type RemoteObject = {
  taken_at?: string | null;
  captured_at?: string | null;
  original_date?: string | null;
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
  // Only on folders, and only when the listing asked for folderTotals: the bytes in the live files
  // below it and when the newest of them was committed on the node.
  tree_size?: number;
  tree_modified_at?: string;
};

// A paired user has two private containers: Files, and the backups their
// devices write. Paths are local to one container.
export type StorageArea = "files" | "backups";

export type StorageSettings = {
  storage_max: string;
  storage_max_bytes: number;
  storage_max_gb: number;
  used_bytes?: number;
  object_count?: number;
  usage_available: boolean;
  restart_required: boolean;
  // The port Leither listens on; absent from older nodes.
  leither_port?: number;
  // Whether visitors get HTTPS downloads, and the port to forward for them; absent from older nodes.
  https_downloads?: boolean;
  https_download_port?: number;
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
let readRpcClient: ReturnType<typeof hprose.Client.create> | null = null;
// A read gives up sooner: the remembered address is trusted until a request fails,
// and a read that fails is retried once at the node's rediscovered address. Writes
// and upload chunks keep the longer wait, since they are not repeated.
const READ_TIMEOUT = 20000, WRITE_TIMEOUT = 45000;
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
  readRpcClient = null;
  uploadRpcClient = null;
}

function client(readOnly = false) {
  requireLeitherRuntime();
  refreshClientsForNode();
  if (readOnly) {
    if (!readRpcClient) {
      readRpcClient = withoutCredentials(hprose.Client.create(`${nodeUrl()}/webapi/`, ["RunMApp"]));
      readRpcClient.timeout = READ_TIMEOUT;
    }
    return readRpcClient;
  }
  if (!rpcClient) {
    rpcClient = withoutCredentials(hprose.Client.create(`${nodeUrl()}/webapi/`, ["RunMApp"]));
    rpcClient.timeout = WRITE_TIMEOUT;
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

// A dedicated transport per cancellable request keeps AbortController scoped
// to this upload. hprose still owns serialization and response decoding.
async function cancellableRPC<T>(entry: string, request: Record<string, unknown>, args: unknown[], signal: AbortSignal, timeout = WRITE_TIMEOUT): Promise<T> {
  signal.throwIfAborted();
  refuseCredentials();
  const url = `${nodeUrl()}/webapi/`;
  const rpc = hprose.Client.create(url, ["RunMApp"]);
  rpc.timeout = timeout;
  rpc.afterFilter.use(async (bytes, context) => {
    let response: Response;
    try {
      response = await fetch(url, {
        method: "POST", credentials: "omit", cache: "no-store",
        body: Uint8Array.from(bytes).buffer,
        signal: AbortSignal.any([signal, AbortSignal.timeout(context.timeout || timeout)]),
      });
    } catch (error) {
      if (signal.aborted) throw signal.reason;
      throw new NodeTransportError(String(error));
    }
    if (!response.ok) throw new Error(`${response.status}:${response.statusText}`);
    return new Uint8Array(await response.arrayBuffer());
  });
  return await rpc.RunMApp(entry, request, args) as T;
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

function waitForPublicBusy(attempt: number, signal?: AbortSignal): Promise<void> {
  signal?.throwIfAborted();
  return new Promise((resolve, reject) => {
    const cancel = () => { clearTimeout(timer); reject(signal?.reason); };
    const timer = setTimeout(() => {
      signal?.removeEventListener("abort", cancel);
      resolve();
    }, Math.min(250 * 2 ** attempt, 2000));
    signal?.addEventListener("abort", cancel, { once: true });
  });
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
const objectVersions=new Map<string,{logical_id:string;expected_revision:string}>();
async function run<T>(entry: string, values: Record<string, unknown> = {}, args: unknown[] = [], binaryChunk = false, signal?: AbortSignal): Promise<T> {
  const fields: Record<string, string> = {};
  for (const [key, value] of Object.entries(values)) fields[key] = String(value);
  const chunk = args[0] instanceof Uint8Array ? args[0] : undefined;
  const scope=`${householdScope()}:${householdGeneration()}:${fields.storage_area??"files"}:`;
  const path=fields.source_path??fields.trash_path??fields.path;
  if(["object_move","object_copy","object_trash","object_purge","trash_restore"].includes(entry)&&path)Object.assign(fields,objectVersions.get(scope+path)??{});
  const result=await householdCall<T>(entry, fields, chunk, binaryChunk, signal);
  const data=result as {objects?:Array<Record<string,unknown>>;object?:Record<string,unknown>};
  for(const row of [...(data.objects??[]),...(data.object?[data.object]:[])])if(row.logical_id&&row.revision)objectVersions.set(scope+String(row.trash_path??row.path),{logical_id:String(row.logical_id),expected_revision:String(row.revision)});
  return result;
}

// Public entries carry no session. A share visitor has no device identity at
// all, so runPublic must not touch the pairing.
export async function probeLeitherNode(nodeID: string) {
  refuseCredentials();
  await useNode(nodeID);
  requireLeitherRuntime();
  const rpc = hprose.Client.create(`${nodeUrl()}/webapi/`, ["GetVar"]);
  rpc.timeout = 8000;
  if (await rpc.GetVar("", "hostid") !== nodeID) throw new NodeTransportError(t("Node unavailable"));
}

// The name Leither gives the node it runs on. Public, like hostid, so it needs no pairing.
export async function getNodeName(): Promise<string> {
  requireLeitherRuntime();
  const rpc = hprose.Client.create(`${nodeUrl()}/webapi/`, ["GetVar"]);
  rpc.timeout = 8000;
  const info = await rpc.GetVar("", "nodeinfo") as { nodeName?: string } | null;
  if (typeof info?.nodeName !== "string") throw new Error("Invalid node response");
  return info.nodeName;
}

export async function runPublic<T>(entry: string, values: Record<string, unknown> = {}, args: unknown[] = [], signal?: AbortSignal,
  priority = nodeCallPriority(String(values.op ?? entry)), readOnly = false, timeout = readOnly ? READ_TIMEOUT : WRITE_TIMEOUT): Promise<T> {
  if (!nodeUrl()) throw new NodeTransportError(t("Node unavailable"));
  requireLeitherRuntime();
  const request = {
    aid: LIFEDRIVE_APP_ID,
    ver: LIFEDRIVE_APP_VERSION,
    api_version: API_VERSION,
    request_id: requestId(),
    ...values,
  };
  let envelope: Envelope<T>;
  const scope = householdScope();
  try {
    for (let attempt = 0; ; attempt++) {
      try {
        envelope = await withNodeCall(`${nodeUrl()}|${LIFEDRIVE_APP_ID}`, priority, signal, async () =>
          signal ? await cancellableRPC<Envelope<T>>(entry, request, args, signal, timeout)
            : (await client(readOnly).RunMApp(entry, request, args)) as Envelope<T>);
      } catch (error) {
        signal?.throwIfAborted();
        // This explicit engine rejection occurs before the entry executes.
        if (attempt >= 6 || !String((error as Error)?.message ?? error).startsWith("app busy: another request is still running for this app")) throw error;
        await waitForPublicBusy(attempt, signal);
        continue;
      }
      // A share's bounded read/ticket request can meet the service's capacity
      // gate while other visitors or covers are active. Wait out that explicit
      // refusal, keeping the same path, offset and file version. Expiry, access,
      // changed files, transport errors and other failures are never replayed.
      if (attempt >= 6 || entry !== "network_share" || envelope?.success !== false ||
          envelope.error?.code !== "lifedrive.share.busy") break;
      nodeResponded(scope);
      // Release the node queue between attempts so a waiting cover cannot hold
      // the foreground download behind its backoff.
      await waitForPublicBusy(attempt, signal);
    }
  }
  catch (error) {
    if (signal?.aborted) throw signal.reason;
    if (error instanceof NodeTransportError) throw error;
    const message = error instanceof Error ? error.message : String(error);
    if (message !== "error" && !/timeout/i.test(message)) { nodeResponded(scope); throw error; }
    throw new NodeTransportError(message);
  }
  nodeResponded(scope);
  if (!envelope || envelope.success !== true || envelope.data === undefined) {
    throw new Error(envelope?.error?.code || "lifedrive.remote.unavailable");
  }
  return envelope.data;
}

export type ShareRecordRemote = {
  token: string; path: string; kind: string; created_at: string; expires_at: string;
  max_viewers: number; viewers_used: number; exhausted?: boolean; password_protected?: boolean;
  max_bytes?: number; auto_approve?: boolean; source?: "files" | "network"; network_name?: string;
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
let volatileViewerToken = "";
export function viewerToken() {
  const key = "lifedrive.share-viewer.v1";
  try {
    const existing = localStorage.getItem(key);
    if (existing) return existing;
    const created = freshToken();
    localStorage.setItem(key, created);
    return created;
  } catch {
    return volatileViewerToken ||= freshToken();
  }
}

export async function createShareOnLeither(path: string, kind: string, expiresAt: string, maxViewers: number, password = "", maxBytes = 0, autoApprove = false, paths?: string[]) {
  const token = freshToken();
  return run<{ share: ShareRecordRemote }>("share_create", {
    token, path, kind: paths?.length ? "folder" : kind, ...(paths?.length ? { paths: JSON.stringify(paths) } : {}), expires_at: expiresAt, max_viewers: String(maxViewers),
    password_hash: password ? await sharePasswordDigest(token, password) : "",
    max_bytes: String(maxBytes),
    ...(autoApprove ? { auto_approve: "1" } : {}),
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
  return run<{ service: string; status: string; storage_authority: string; server_version?: string; node_id?: string; drive_downloads?: number; drive_file_downloads?: number }>("health");
}

// A folder, or items chosen in one folder, as one ZIP the node streams (drive_downloads.go in the
// household service). Only a node whose health reports drive_downloads offers it.
export async function driveDownloadUrl(origin: string, paths: string[], area: StorageArea = "files") {
  const result = await run<{ ticket: string; name: string }>("drive_download", { paths: JSON.stringify(paths), storage_area: area });
  return { url: relayDownloadUrl(origin, result.ticket), name: result.name };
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

// The picture goes to the node in one request with the name and bio saved
// alongside it. The picker caps it at 1.5 MB, which the node checks again.
export async function uploadProfileAvatar(file: File, profile: { displayName: string; bio: string }): Promise<OwnerProfile> {
  const bytes = new Uint8Array(await file.arrayBuffer());
  const result = await run<{ profile: OwnerProfile }>("profile_avatar_set", {
    display_name: profile.displayName,
    bio: profile.bio,
    mime_type: file.type,
  }, [bytes]);
  return result.profile;
}

async function pagedObjects(entry:string,values:Record<string,string>) {
  const objects:RemoteObject[]=[];let cursor="";const seen=new Set<string>();const generation=householdGeneration();
  do {const result=await run<{objects:RemoteObject[];truncated?:boolean;next_cursor?:string}>(entry,{...values,cursor,content_generation:generation});
    objects.push(...(result.objects??[]));cursor=result.next_cursor??"";
    if(!cursor&&result.truncated)throw new Error(t("The node returned an incomplete listing."));
    if(cursor&&seen.has(cursor))throw new Error(t("The node repeated a listing page."));seen.add(cursor);
  } while(cursor);
  return objects;
}
export async function listLeitherObjects(path = "/", options: { recursive?: boolean; foldersOnly?: boolean; area?: StorageArea; folderTotals?: boolean } = {}) {
  return {objects:await pagedObjects("drive_list",{path,recursive:String(options.recursive??false),folders_only:String(options.foldersOnly??false),storage_area:options.area??"files",...(options.folderTotals?{folder_totals:"true"}:{})}),truncated:false};
}
export async function listLeitherTrash(area:StorageArea="files") {return pagedObjects("trash_list",{storage_area:area})}

export async function searchLeither(query:string,area:StorageArea="files") {return {objects:await pagedObjects("drive_search",{query,storage_area:area}),truncated:false}}

export type UploadCancellationResult = "cancelled" | "saving" | "pending";
export type UploadCancellationTicket = {
  uploadID: string; size: number; completionRequested: boolean;
} & ({ kind: "owner"; scope: string; generation: string; scratchMID: string } |
     { kind: "link"; node: string; token: string; viewer: string; password_hash: string });
type UploadLifecycle = { checkpoint?: (ticket: UploadCancellationTicket) => void; saving?: () => void; retrying?: (retry: number, maxRetries: number) => void; disconnected?: () => void };
export class CancelledUpload extends Error {
  constructor(public result: UploadCancellationResult, public ticket: UploadCancellationTicket) { super("Upload cancellation"); }
}

// The ordinary deadlines apply: a busy node answered an abort 46 s after it was
// sent (gen8, 2026-11-24), so a 10 s limit left a cancelled upload pending.
export async function confirmUploadCancellation(ticket: UploadCancellationTicket): Promise<UploadCancellationResult> {
  try {
    let reply: {state?: string};
    if(ticket.kind === "owner") {
      if(ticket.scope !== householdScope() || ticket.generation !== householdGeneration()) return "pending";
      reply = await run("upload_abort", {content_generation:ticket.generation, upload_id:ticket.uploadID, scratch_mid:ticket.scratchMID});
    } else {
      if(ticket.node !== nodeUrl()) return "pending";
      reply = await runPublic("link_upload_abort", {token:ticket.token, viewer:ticket.viewer, password_hash:ticket.password_hash, upload_id:ticket.uploadID});
    }
    if(reply.state === "aborted") return "cancelled";
    if(reply.state === "staged" || reply.state === "committed") return "saving";
  } catch(error) {
    if(ticket.kind === "link" && !ticket.completionRequested && error instanceof Error && error.message === "lifedrive.upload.expired") return "cancelled";
    if(ticket.kind === "owner" && error instanceof Error && error.message === "upload expired or belongs to another device") {
      if(!ticket.completionRequested) return "cancelled";
      try {
        const status = await run<{next_offset:number}>("upload_status", {content_generation:ticket.generation,upload_id:ticket.uploadID});
        if(status.next_offset === ticket.size) return "saving";
      } catch { /* Keep an uncertain cancellation for a later retry. */ }
    }
  }
  return "pending";
}

// How long a transfer may go without the node confirming more bytes. A browser
// is never suspended, so this long without progress means the transfer has
// stalled; the abort that follows frees its bytes on the node at once.
const UPLOAD_STALL_LIMIT = 5 * 60_000;

export async function uploadToLeither(
  file: File,
  item: { parentPath: string; kind: string },
  onProgress?: (progress: number) => void,
  signal?: AbortSignal,
  lifecycle: UploadLifecycle = {},
): Promise<RemoteObject> {
  signal?.throwIfAborted();
  requireLeitherRuntime();
  const generation=householdGeneration(), scope=householdScope();
  const begun = await run<{
    upload_id: string;
    scratch_mid: string;
    target_path: string;
    chunk_size: number;
    min_chunk_size?: number;
    max_chunk_size?: number;
    // 1 when the node takes a chunk as a binary argument, up to this size.
    binary_chunks?: number;
    binary_max_chunk_size?: number;
  }>("upload_begin", { content_generation:generation,
    parent_path: item.parentPath,
    name: file.name,
    size: String(file.size),
    // Marks the staging MiMei this upload writes into, so two uploads running
    // at once cannot share one.
    upload_token: freshToken(),
  }, [], false, signal);
  const uploadId = begun.upload_id;
  const scratchMid = begun.scratch_mid;
  const ticket: UploadCancellationTicket = {kind:"owner",scope,generation,uploadID:uploadId,scratchMID:scratchMid,size:file.size,completionRequested:false};
  lifecycle.checkpoint?.(ticket);
  // A node that takes binary chunks starts at its own chunk size and adapts within what it
  // advertises: doubling after a request under 1.5 s, halving after one over 4 s. The earlier
  // rule wanted a reply under 500 ms, which no request achieves, so large files stayed small.
  // Any other node keeps a fixed 2 MiB, as TweetWeb's attachment upload sends.
  const binary = begun.binary_chunks === 1;
  const minChunkSize = 256 * 1024;
  const maxChunkSize = binary
    ? Math.max(minChunkSize, Math.floor(Number(begun.binary_max_chunk_size) || 4 * 1024 * 1024))
    : Math.min(2 * 1024 * 1024, Math.max(64 * 1024, Math.floor(Number(begun.max_chunk_size) || 4 * 1024 * 1024)));
  let chunkSize = binary
    ? Math.min(maxChunkSize, Math.max(minChunkSize, Math.floor(Number(begun.chunk_size) || 4 * 1024 * 1024)))
    : maxChunkSize;
  let offset = 0;
  // While bytes are being sent, a watchdog checks how far the node has confirmed. After
  // UPLOAD_STALL_LIMIT with no confirmed progress it stops the transfer, which is then
  // aborted on the node like any failed upload. It replaces a count of five transport
  // failures. It stops before upload_complete: from then on the node owns the file.
  const stall = new AbortController();
  const transfer = signal ? AbortSignal.any([signal, stall.signal]) : stall.signal;
  let progressAt = Date.now();
  const watchdog = setInterval(() => {
    if (Date.now() - progressAt >= UPLOAD_STALL_LIMIT) stall.abort(new Error(t("No progress for 5 minutes")));
  }, 10_000);
  const advanced = (next: number) => { if (next > offset) progressAt = Date.now(); offset = next; };
  onProgress?.(1);
  try {
    transfer.throwIfAborted();
    while (offset < file.size) {
      transfer.throwIfAborted();
      const bytes = new Uint8Array(await file.slice(offset, Math.min(file.size, offset + chunkSize)).arrayBuffer());
      transfer.throwIfAborted();
      const chunkStartedAt = performance.now();
      let written: { next_offset: number };
      try {
        written = await run<{ next_offset: number }>("upload_write", { content_generation:generation,
          upload_id: uploadId,
          offset: String(offset),
        }, [bytes], binary, transfer);
      } catch (error) {
        // The node did not answer, so this chunk may or may not have arrived. The
        // node knows how far the upload got: ask it, and go on from there in
        // smaller chunks, rather than abandoning everything already sent.
        if (!(error instanceof NodeTransportError) || transfer.aborted) throw error;
        await new Promise(resolve => setTimeout(resolve, 2000));
        transfer.throwIfAborted();
        try {
          const status = await run<{ next_offset: number }>("upload_status", { content_generation:generation, upload_id: uploadId }, [], false, transfer);
          const resumeAt = Number(status.next_offset);
          if (!Number.isSafeInteger(resumeAt) || resumeAt < 0 || resumeAt > file.size) throw new Error("lifedrive.upload.invalid_offset");
          advanced(resumeAt);
        } catch (statusError) {
          if (!(statusError instanceof NodeTransportError)) throw statusError;
        }
        chunkSize = Math.max(binary ? minChunkSize : 64 * 1024, Math.floor(chunkSize / 2));
        continue;
      }
      const nextOffset = Number(written.next_offset);
      if (!Number.isSafeInteger(nextOffset) || nextOffset <= offset || nextOffset > file.size) {
        throw new Error("lifedrive.upload.invalid_offset");
      }
      advanced(nextOffset);
      if (binary) {
        const chunkDuration = performance.now() - chunkStartedAt;
        if (bytes.byteLength === chunkSize && chunkDuration < 1500) chunkSize = Math.min(maxChunkSize, chunkSize * 2);
        else if (chunkDuration > 4000) chunkSize = Math.max(minChunkSize, Math.floor(chunkSize / 2));
      }
      onProgress?.(Math.max(2, Math.min(95, Math.round((offset / Math.max(1, file.size)) * 95))));
    }
    clearInterval(watchdog);
    transfer.throwIfAborted();
    lifecycle.saving?.();
    ticket.completionRequested=true;lifecycle.checkpoint?.(ticket);
    const completed = await run<{ object: RemoteObject }>("upload_complete", { content_generation:generation,
      upload_id: uploadId,
      scratch_mid: scratchMid,
      target_path: begun.target_path,
      size: String(file.size),
      mime_type: file.type || "application/octet-stream",
      kind: item.kind,
    }, [], false, signal);
    onProgress?.(100);
    return completed.object;
  } catch (error) {
    if(signal?.aborted) throw new CancelledUpload(await confirmUploadCancellation(ticket), ticket);
    try { await run("upload_abort", { content_generation:generation, upload_id: uploadId, scratch_mid: scratchMid }); } catch { /* best-effort cleanup */ }
    throw error;
  } finally {
    clearInterval(watchdog);
  }
}

// Uploading over a link is the mirror of uploadToLeither for a visitor: no
// session exists, so every call re-presents the token, the password digest and
// this browser's viewer token. The destination folder lives on the record --
// the uploader supplies only a filename.
// connectionLost: the browser could not reach the node at all, as opposed to the node refusing the call.
class LinkUploadInterrupted extends Error { constructor(message:string,readonly resumable:boolean,readonly connectionLost=false){super(message)} }
type LinkUploadResult = { display_name: string; plaintext_size: number; uploads_used: number; max_uploads: number; held_for_owner?: boolean; storage_state?: "staged" };

// Only nodes that acknowledge staged deliveries need a batch signal. A lost
// signal delays conversion until the server's idle timeout, never receipt.
export async function signalLinkBatch(token: string, password: string, batch: string, action: "active" | "paused" | "finish") {
  if (isPublicShareGateway()) return;
  const request = {token, viewer: viewerToken(), password_hash: sharePasswordDigest(token, password), batch_id: batch, batch_action: action};
  for (let attempt = 0; attempt < (action === "finish" ? 2 : 1); attempt++) {
    try {
      await runPublic("link_upload_batch", request, [], AbortSignal.timeout(5000));
      return;
    } catch { /* The server also recovers abandoned batches. */ }
  }
}

export async function uploadOverLink(
  file: File, token: string, password: string,
  onProgress?: (progress: number, sentBytes: number) => void, signal?: AbortSignal,
  lifecycle: UploadLifecycle = {}, dir = "", batch = "",
): Promise<LinkUploadResult> {
  if (isPublicShareGateway()) throw new Error("lifedrive.share.direct_upload_required");
  // Stable across a reload/reselection. Include content samples as well as
  // metadata so replacing a file does not accidentally reuse its receipt.
  const hash = sha256.create();
  hash.update(new TextEncoder().encode(JSON.stringify([dir,file.name,file.size,file.lastModified])));
  hash.update(new Uint8Array(await file.slice(0,65536).arrayBuffer()));
  hash.update(new Uint8Array(await file.slice(Math.max(65536,file.size-65536)).arrayBuffer()));
  const key = Array.from(hash.digest(),byte=>byte.toString(16).padStart(2,"0")).join("");
  const maxRetries = 4;
  // "Busy" means the node is still running an earlier call for this file, typically a save that
  // outlasted this browser's wait. That call finishes, so it is waited out for as long as one call
  // may take (the 600 s RPC timeout) instead of spending the few retries on it.
  const busyPollMs = 5000, busyLimitMs = 600000;
  let busySince = 0;
  // A broken connection is not spent against the retries: the file key resumes the staged bytes or
  // finds the saved receipt, so the same file is tried again, backing off to every 30 s, until the
  // node answers. The sender can still cancel it.
  let disconnects = 0;
  let ticket: UploadCancellationTicket | undefined;
  const trackedLifecycle: UploadLifecycle = {...lifecycle, checkpoint: value => {
    ticket = value;
    lifecycle.checkpoint?.(value);
  }};
  const pause = (ms:number) => new Promise<void>((resolve,reject)=>{
    const stop=()=>{clearTimeout(timer);reject(signal?.reason)};
    const timer=setTimeout(()=>{signal?.removeEventListener("abort",stop);resolve()},ms);
    signal?.addEventListener("abort",stop,{once:true});
    if(signal?.aborted)stop();
  });
  try {
    for(let attempt=0;;) {
      signal?.throwIfAborted();
      try { return await uploadOverLinkAttempt(file,token,password,onProgress,signal,trackedLifecycle,dir,key,batch); }
      catch(error) {
        const code=error instanceof Error?error.message:"";
        if(!signal?.aborted && error instanceof LinkUploadInterrupted && code==="lifedrive.upload.busy") {
          busySince ||= Date.now();
          if(Date.now()-busySince<busyLimitMs){await pause(busyPollMs);continue}
        } else busySince=0;
        if(!signal?.aborted && error instanceof LinkUploadInterrupted && error.connectionLost && error.resumable) {
          lifecycle.disconnected?.();
          await pause(Math.min(30000,2000*2**disconnects));
          disconnects++;
          continue;
        }
        disconnects=0;
        // Retry temporary failures, including begin failures before a handle is
        // returned. The stable file key recovers staged bytes or a saved receipt.
        if(signal?.aborted || !(error instanceof LinkUploadInterrupted) || !error.resumable || attempt>=maxRetries ||
          /too_large|exhausted|password|share\.expired|not_found|invalid_upload|invalid_chunk|invalid_completion|invalid_offset|invalid_token|already_sent/.test(code) ||
          /^(?!408:|429:)4\d\d:/.test(code))throw error;
        lifecycle.retrying?.(attempt+1,maxRetries);
        await pause(1000*2**attempt);
        attempt++;
      }
    }
  } catch(error) {
    // Cancellation during backoff must release the last known staged upload,
    // just as cancellation during a write does.
    if(signal?.aborted && ticket && !(error instanceof CancelledUpload)) {
      throw new CancelledUpload(await confirmUploadCancellation(ticket),ticket);
    }
    throw error;
  }
}

async function uploadOverLinkAttempt(
  file: File,
  token: string,
  password: string,
  onProgress?: (progress: number, sentBytes: number) => void,
  signal?: AbortSignal,
  lifecycle: UploadLifecycle = {},
  // For a file chosen as part of a folder: the folder it sat in, relative to the folder the sender chose.
  dir = "",
  fileKey = "", batch = "",
): Promise<LinkUploadResult> {
  signal?.throwIfAborted();
  requireLeitherRuntime();
  const credentials = {
    token, viewer: viewerToken(),
    password_hash: await sharePasswordDigest(token, password),
  };
  const call = async <T>(entry: string, values: Record<string, unknown>, args: unknown[] = [], requestSignal: AbortSignal | null | undefined = signal) => {
    requestSignal?.throwIfAborted();
    const request = {
      aid: LIFEDRIVE_APP_ID, ver: LIFEDRIVE_APP_VERSION, api_version: API_VERSION,
      request_id: requestId(), ...credentials, ...values,
    };
    const envelope = requestSignal ? await cancellableRPC<Envelope<T>>(entry, request, args, requestSignal, 600000) : (await uploadClient().RunMApp(entry, request, args)) as Envelope<T>;
    if (!envelope || envelope.success !== true || envelope.data === undefined) {
      throw new Error(envelope?.error?.code || "lifedrive.remote.unavailable");
    }
    return envelope.data;
  };
  type LinkUploadBegin = LinkUploadResult & { stored?: boolean; resume_supported?: boolean; next_offset?: number; upload_id: string; chunk_size: number; min_chunk_size?: number; max_chunk_size?: number };
  let begun: LinkUploadBegin;
  try {
    begun = await call<LinkUploadBegin>("link_upload_begin", { batch_id: batch, file_key: fileKey, name: file.name, size: String(file.size), ...(dir ? { dir } : {}) });
  } catch(error) {
    throw new LinkUploadInterrupted(error instanceof Error?error.message:String(error),true,error instanceof NodeTransportError);
  }
  if(begun.stored){onProgress?.(100,file.size);return begun}
  const uploadId = begun.upload_id;
  const ticket: UploadCancellationTicket = {kind:"link",node:nodeUrl(),...credentials,uploadID:uploadId,size:file.size,completionRequested:false};
  lifecycle.checkpoint?.(ticket);
  const minChunkSize = Math.max(64 * 1024, Math.min(1024 * 1024, Math.floor(Number(begun.min_chunk_size) || 256 * 1024)));
  const maxChunkSize = Math.max(minChunkSize, Math.min(4 * 1024 * 1024, Math.floor(Number(begun.max_chunk_size) || 4 * 1024 * 1024)));
  let chunkSize = Math.max(minChunkSize, Math.min(maxChunkSize, Math.floor(Number(begun.chunk_size) || 1024 * 1024)));
  let offset = Number(begun.next_offset ?? 0);
  if(!Number.isSafeInteger(offset)||offset<0||offset>file.size)throw new Error("lifedrive.upload.invalid_offset");
  const reportStagedProgress = () => onProgress?.(Math.round(offset / Math.max(1, file.size) * 95), offset);
  reportStagedProgress();
  // Failed resumable transfers keep their staged bytes for the next begin.
  try {
    signal?.throwIfAborted();
    while (offset < file.size) {
      signal?.throwIfAborted();
      const bytes = new Uint8Array(await file.slice(offset, Math.min(file.size, offset + chunkSize)).arrayBuffer());
      signal?.throwIfAborted();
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
      reportStagedProgress();
    }
    signal?.throwIfAborted();
    lifecycle.saving?.();
    ticket.completionRequested=true;lifecycle.checkpoint?.(ticket);
    const stored = await call<LinkUploadResult>(
      "link_upload_complete", { batch_id: batch, upload_id: uploadId, name: file.name, size: String(file.size) });
    onProgress?.(100,file.size);
    return stored;
  } catch (error) {
    if(signal?.aborted) throw new CancelledUpload(await confirmUploadCancellation(ticket), ticket);
    // A retry reopens the staged bytes. Only explicit cancellation discards
    // resumable work; older nodes retain their original cleanup behavior.
    if(!begun.resume_supported)try { await call("link_upload_abort", { upload_id: uploadId }, [], null); } catch { /* best-effort cleanup */ }
    throw new LinkUploadInterrupted(error instanceof Error?error.message:String(error),!!begun.resume_supported,error instanceof NodeTransportError);
  }
}

export type PendingDelivery = {
  pending_path: string; token: string; display_name: string; kind: string;
  plaintext_size: number; media_type: string; destination: string;
  // Unix seconds when the node discards it unless it is kept.
  discard_at?: number;
};

// What an anonymous sender delivered over an upload link and nobody has agreed
// to yet. It waits in the drive's holding area until the owner keeps or
// discards it. See docs/LIFEDRIVE_PENDING_DELIVERIES.md.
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

export async function trashOnLeither(path: string, area: StorageArea = "files") {
  return run<{ original_path: string; trash_path: string }>("object_trash", { path, storage_area: area });
}

export async function restoreOnLeither(trashPath: string, destinationParent: string, name: string, area: StorageArea = "files") {
  return run<{ original_path: string; destination_path: string }>("trash_restore", {
    trash_path: trashPath,
    destination_parent: destinationParent,
    name,
    storage_area: area,
  });
}

export async function purgeOnLeither(trashPath: string, area: StorageArea = "files") {
  return run<{ trash_path: string; purged: boolean }>("object_purge", { trash_path: trashPath, storage_area: area });
}

// Where this browser reads a file of its own drive.
//
// A committed file is addressed by its IPFS CID, which Leither serves itself
// with byte ranges -- the way TweetWeb plays media -- so a video streams and
// seeks and no byte passes through the interpreter. That is a deliberate
// convenience for an approved device's own browsing: a CID is readable by
// anyone who holds it, so sharing never hands one out and issues a scoped share
// token instead. A backup still being prepared on the node has no CID yet and
// is read through a short-lived ticket.
export async function fileContentUrl(object: RemoteObject, area: StorageArea = "files", requireRanges = false) {
  let contentId = object.content_id;
  if (!contentId) {
    // Upload completion may return a staged object. Resolve its current CID
    // instead of keeping that pre-commit snapshot until the folder refreshes.
    const current = await run<Partial<RemoteObject>>("file_get_info", { path: object.path, storage_area: area });
    contentId = current.content_id;
  }
  if (contentId) return `${nodeUrl()}/ipfs/${encodeURIComponent(contentId)}`;
  // The interpreter's ticket endpoint cannot return native HTTP byte ranges.
  // A browser video must use a committed CID or the upload's local Blob.
  if (requireRanges) throw new Error("lifedrive.file.preparing_preview");
  return householdFile(object.path, area);
}

export async function readFromLeither(object: RemoteObject, area: StorageArea = "files", signal?: AbortSignal, progress?: DownloadProgress): Promise<Blob> {
  const response = await fetchNodeFile(await fileContentUrl(object, area), signal);
  if (!response.ok) throw new Error(`lifedrive.file.read_failed:${response.status}`);
  const blob = await mediaResponseBlob(response, object.plaintext_size, progress);
  if (blob.size !== object.plaintext_size) throw new Error("lifedrive.file.incomplete_read");
  return object.media_type ? blob.slice(0, blob.size, object.media_type) : blob;
}

// A video's cover, drawn by the node from the committed file. "pending" means
// the node has queued one and names how long to wait before asking again.
export type VideoPoster = { status: string; bytes?: string; media_type?: string; retry_after?: number; content_id?: string };

export async function videoPoster(object: RemoteObject, area: StorageArea = "files") {
  return run<VideoPoster>("video_poster", { path: object.path, content_id: object.content_id ?? "", storage_area: area });
}

// The node's cover for a photo or video, asked together with the other covers on screen
// (the phones' "thumbnails" request); a node without it is asked one file at a time.
export function fileThumbnail(object: RemoteObject, area: StorageArea = "files"): Promise<NodeThumbnail> {
  const items = (list: { path: string; contentID: string }[]) => JSON.stringify(list.map(item => ({ path: item.path, content_id: item.contentID })));
  return requestThumbnail(`files:${householdScope()}:${householdGeneration()}:${area}`, { path: object.path, contentID: object.content_id ?? "" },
    async list => (await run<{ thumbnails?: never[] }>("thumbnails", { items: items(list), storage_area: area })).thumbnails ?? [],
    async item => parseNodeThumbnail(await run<VideoPoster>("video_poster", { path: item.path, content_id: item.contentID, storage_area: area })));
}

export async function copyBackupToFiles(sourcePath: string, destinationParent: string, name: string) {
  return run<{ destination_path?: string }>("backup_copy_to_files", {
    source_path: sourcePath, destination_parent: destinationParent, name,
  });
}

// Retains a file someone shared on this browser's node and adds it to Files.
// Only a bare CID is accepted; the node validates it before pinning.
export async function pinSharedFile(cid: string, name: string) {
  return run<{ pinned?: boolean }>("ipfs_pin", { cid, name });
}

// Opens a share on the sender's node, the way a visitor would: no session of
// this browser's travels there. The node checks the password, expiry and viewer
// limit before it names the file.
export async function openShareOnNode(nodeId: string, token: string, password = "") {
  const query = new URLSearchParams({
    aid: LIFEDRIVE_APP_ID, ver: LIFEDRIVE_APP_VERSION, entry: "share_open", token,
    viewer: viewerToken(), password_hash: password ? sharePasswordDigest(token, password) : "",
  });
  const open = async (fresh: boolean, signal?: AbortSignal) => {
    const base = await locateNode(nodeId, fresh);
    if (!base) throw new Error("lifedrive.share.node_unreachable");
    return fetch(`${base}/entry?${query}`, { credentials: "omit", signal });
  };
  // The remembered address is the sender's node until nothing answers there;
  // only then is the node found again.
  let response: Response;
  try { response = await open(false, AbortSignal.timeout(20000)); }
  catch { response = await open(true); }
  const payload = await response.json() as Envelope<{ share: ShareRecordRemote; share_mid: string; name: string; content_id?: string }>;
  if (!response.ok || payload.success !== true || !payload.data) {
    throw new Error(payload?.error?.code || "lifedrive.remote.unavailable");
  }
  return payload.data;
}

export async function fetchNodeFile(url: string, signal?: AbortSignal): Promise<Response> {
  const scope = householdScope();
  return nodeRequest(true, async () => {
    let response: Response;
    const deadline = AbortSignal.timeout(45000);
    try { response = await fetch(url, { credentials: "omit", cache: "no-store", signal: signal ? AbortSignal.any([deadline, signal]) : deadline }); }
    // A download the person cancelled is not a node fault.
    catch (error) { if (signal?.aborted) throw error; throw new NodeTransportError(String(error)); }
    nodeResponded(scope);
    return response;
  });
}
