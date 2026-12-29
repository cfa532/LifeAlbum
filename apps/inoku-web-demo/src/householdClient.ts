import { t } from "./i18n";
import { configureNodeConnection, nodeRequest, NodeTransportError, nodeResponded, stopNodeConnection } from "./nodeConnection";
// Persist only this browser's approved session, never the phone's identity.
import { sealHousehold } from "./householdTransport";
import { ed25519 } from "@noble/curves/ed25519.js";
import { sha256 } from "@noble/hashes/sha2.js";
import { useNode, nodeUrl, refreshNode, whoAnswersAtNode, LIFEDRIVE_APP_ID } from "./leitherRuntime";
import { probeLeitherNode, runPublic } from "./leitherClient";
import { nodeCallPriority } from "./nodeCallQueue";
export type HouseholdBinding = { user_id: string; device_id: string; node_id: string; endpoint: string; drive_mid: string; identity_mid: string; display_name: string; label?: string; administrator: boolean; manage_devices: boolean };
export type Invitation = { type: string; transport?: string; transport_key?: string; version: number; request_id: string; secret: string; node_id: string; endpoint: string; app_id: string; expires: number };
type Saved = { privateKey: Uint8Array; publicKey: string; invitation: Invitation; binding?: HouseholdBinding; expiresAt?: number };
let saved: Saved | undefined;
export class ContentChanged extends Error { constructor() { super(t("The drive changed. Refresh it before retrying; local files are preserved.")); } }
let observedScope = "", observedGeneration = "0";
export function householdScope() { const b=saved?.binding;return b?`${b.node_id}:${b.user_id}:${b.drive_mid}`:""; }
function newer(a:string,b:string) { return a.length>b.length || (a.length===b.length&&a>b); }
export function householdGeneration():string {
  const scope=householdScope();if(!scope)return "0";
  // One immutable marker per reset avoids concurrent tabs overwriting a
  // larger generation with a smaller one. Markers contain no credentials.
  const prefix=`lifedrive.generation:${scope}:`;let generation="0";
  for(let i=0;i<localStorage.length;i++){const key=localStorage.key(i)??"";if(key.startsWith(prefix)){const value=key.slice(prefix.length);if(/^(0|[1-9][0-9]{0,19})$/.test(value)&&newer(value,generation))generation=value}}
  if(observedScope!==scope){observedScope=scope;observedGeneration=generation}
  else if(newer(generation,observedGeneration)){observedGeneration=generation;dispatchEvent(new CustomEvent("lifedrive-content-reset",{detail:{scope,generation}}))}
  return generation;
}
addEventListener("storage",event=>{if(event.key?.startsWith("lifedrive.generation:"))householdGeneration()});
function acceptGeneration(result:{content_generation?:string;content_reset_mode?:string},sent:string){
  // Replies without a generation (refusals before the device is identified,
  // such as a revoked device) are not fenced; their own error must surface.
  if(!householdScope()||result.content_generation===undefined)return;
  const received=result.content_generation;if(!/^(0|[1-9][0-9]{0,19})$/.test(received))throw new Error(t("Invalid drive generation"));
  const current=householdGeneration();
  if(newer(received,current)){localStorage.setItem(`lifedrive.generation:${householdScope()}:${received}`,result.content_reset_mode??"rebuild");householdGeneration();throw new ContentChanged()}
  if(received!==current||sent!==current)throw new ContentChanged();
}
const sessionScope = `${LIFEDRIVE_APP_ID}:${new URLSearchParams(location.search).get("n") || location.origin}`;
const sessionStore = "sessions";
export class HouseholdSessionEnded extends Error {
  constructor() { super(t("This browser’s session expired or was removed. Scan a new code with your phone to pair again.")); }
}

async function sessionDatabase(): Promise<IDBDatabase> {
  return new Promise((resolve, reject) => {
    const request = indexedDB.open("lifedrive-browser-sessions-v1", 1);
    request.onupgradeneeded = () => request.result.createObjectStore(sessionStore);
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(new Error(t("This browser could not open its saved session. Allow site storage to stay paired.")));
  });
}

// Compare the public key before updating/deleting so a late request in another
// tab cannot overwrite a newer pairing or resurrect a forgotten session.
async function storedSession(mode: "read" | "save" | "refresh" | "delete", value?: Saved): Promise<Saved | undefined> {
  const database = await sessionDatabase();
  return new Promise((resolve, reject) => {
    const transaction = database.transaction(sessionStore, mode === "read" ? "readonly" : "readwrite");
    const records = transaction.objectStore(sessionStore);
    const request = records.get(sessionScope);
    let result: Saved | undefined;
    request.onsuccess = () => {
      result = request.result as Saved | undefined;
      if (mode === "save" && saved !== value) { transaction.abort(); return; }
      if (mode === "save" || (mode === "refresh" && result?.publicKey === value?.publicKey)) {
        // Concurrent responses may arrive out of order; never shorten expiry.
        records.put({...value!, expiresAt: Math.max(value?.expiresAt ?? 0, result?.publicKey === value?.publicKey ? result?.expiresAt ?? 0 : 0)}, sessionScope);
      } else if (mode === "delete" && (!value || result?.publicKey === value.publicKey)) records.delete(sessionScope);
    };
    transaction.oncomplete = () => { database.close(); resolve(result); };
    transaction.onabort = transaction.onerror = () => { database.close(); reject(new Error(t("This browser could not save its session. Allow site storage to stay paired."))); };
  });
}
function base64url(bytes: Uint8Array) { let binary="";for(let i=0;i<bytes.length;i+=8192)binary+=String.fromCharCode(...bytes.subarray(i,i+8192));return btoa(binary).replaceAll("+","-").replaceAll("/","_").replace(/=+$/,""); }
export function householdNonce() { return base64url(crypto.getRandomValues(new Uint8Array(32))); }
async function store(value?: Saved) {
  // A QR request is not an approved session. It stays in memory until approval.
  if (value?.binding) {
    if (!value.expiresAt) throw new Error(t("Update your node’s identity service to keep this browser paired for seven days of inactivity."));
    await storedSession("save", value);
  }
}
export async function loadHousehold() {
  if (!saved) {
    const record = await storedSession("read");
    if (record) {
      const node = new URLSearchParams(location.search).get("n");
      const valid = record.binding && record.invitation?.app_id === LIFEDRIVE_APP_ID &&
        (!node || record.invitation.node_id === node) && record.binding.node_id === record.invitation.node_id &&
        record.privateKey instanceof Uint8Array && record.privateKey.length === 32 &&
        base64url(ed25519.getPublicKey(record.privateKey)) === record.publicKey;
      if (!valid || !Number.isFinite(record.expiresAt) || !record.expiresAt || record.expiresAt <= Date.now()) {
        await storedSession("delete", record);
        if (record.privateKey instanceof Uint8Array) record.privateKey.fill(0);
        if (valid) throw new HouseholdSessionEnded();
      } else saved = record;
    }
  }
  return saved?.binding;
}
// The approved pairing, if this browser has one. Undefined once it is forgotten
// or the node has ended it.
export function householdBinding() {
  return saved?.binding;
}
export async function forgetHouseholdDevice() {
  const current = saved;
  await storedSession("delete", current);
  current?.privateKey.fill(0);
  if (saved === current) { saved = undefined; stopNodeConnection(); }
}

async function acceptResponse<T>(current: Saved, result: {success?: boolean; data?: unknown; session_expires_at?: number; content_generation?:string; content_reset_mode?:string; error?: {code?: string}}, sent:string): Promise<T> {
  if (saved !== current) throw new Error(t("This browser’s pairing changed. Please try again."));
  acceptGeneration(result,sent);
  if (result.success !== true) {
    const code = result.error?.code || t("The node refused this request.");
    if (current.binding && (code === "device access revoked or not enrolled" || code === "browser access revoked")) {
      if (saved === current) await forgetHouseholdDevice();
      throw new HouseholdSessionEnded();
    }
    throw new Error(code);
  }
  if (typeof result.session_expires_at === "number" && result.session_expires_at > 0) {
    current.expiresAt = Math.max(current.expiresAt ?? 0, result.session_expires_at * 1000);
    if (current.binding) await storedSession("refresh", current);
  }
  return result.data as T;
}

export async function beginBrowserPairing(label: string) {
  const nodeID = new URLSearchParams(location.search).get("n");
  if (nodeID) await useNode(nodeID);
  const householdInfo = () => runPublic<{node_id:string;app_id:string;transport_key:string;browser_pairing:number;browser_idle_seconds?:number}>("household_info", {}, [], undefined, undefined, true);
  // The remembered address may belong to a network this browser has left. As in
  // householdCallOnce, a failed request there retires it; this read then runs once more.
  const info = await householdInfo().catch(async error => {
    if (!(error instanceof NodeTransportError) && await whoAnswersAtNode() !== "other") throw error;
    await refreshNode();
    return householdInfo();
  });
  if (info.browser_pairing !== 1 || info.app_id !== LIFEDRIVE_APP_ID || (nodeID && info.node_id !== nodeID)) throw new Error(t("Update the node’s household service to enable browser pairing."));
  if (info.browser_idle_seconds !== 7*24*60*60) throw new Error(t("Update your node’s identity service to keep this browser paired for seven days of inactivity."));
  label = label.trim();
  if (!label || label.length > 80 || new TextEncoder().encode(label).length > 240 || /[\r\n\0]/.test(label)) throw new Error(t("Enter a browser name of up to 80 characters."));
  await forgetHouseholdDevice();
  const privateKey = ed25519.utils.randomSecretKey();
  const publicKey = base64url(ed25519.getPublicKey(privateKey));
  const requestID = householdNonce(), expires = Math.floor(Date.now()/1000)+600;
  const proof = ["lifedrive-browser-pair/v1",requestID,info.node_id,info.app_id,publicKey,String(expires),label].join("\n");
  const signature = base64url(ed25519.sign(new TextEncoder().encode(proof),privateKey));
  saved = {privateKey,publicKey,invitation:{type:"lifedrive-browser-pair",version:1,transport:"leither",transport_key:info.transport_key,node_id:info.node_id,app_id:info.app_id,endpoint:nodeUrl(),request_id:requestID,secret:"",expires}};
  // Percent-encode each value rather than using URLSearchParams, which writes a
  // space as "+". The phone parses this as a URI, where "+" stays literal, so a
  // label such as "Chrome Mac 1" came back as "Chrome+Mac+1" and failed the
  // signature over the original label.
  const fields: Record<string,string> = {r:requestID,n:info.node_id,a:info.app_id,k:publicKey,x:String(expires),l:label,s:signature,t:info.transport_key};
  const query = Object.entries(fields).map(([key,value])=>`${key}=${encodeURIComponent(value)}`).join("&");
  return {payload:`lifedrive://browser-pair/v1?${query}`,expires};
}

export async function finishBrowserPairing() {
  const current = saved;
  if (!current || current.invitation.type !== "lifedrive-browser-pair") throw new Error(t("Show a new browser code."));
  const result = await householdCall<HouseholdBinding & {status?:string}>("devices.browser_status",{request_id:current.invitation.request_id});
  if (saved !== current) throw new Error(t("Browser code replaced."));
  if (result.user_id) { current.binding = result; await store(current); }
  return result;
}
export function startNodeConnection() {
  const current = saved;
  if (!current?.binding) return;
  configureNodeConnection(householdScope(), async () => {
    if (current.invitation.transport === "leither") await probeLeitherNode(current.invitation.node_id);
    else {
      // Any HTTP response from the paired endpoint proves it is accessible.
      await fetch(`${new URL(current.invitation.endpoint).origin}/v1/request`, {
        credentials: "omit", cache: "no-store", signal: AbortSignal.timeout(8000),
      });
    }
  });
}
function readOnlyNodeOperation(op: string) {
  return ["identity.get", "content.state", "drive_list", "trash_list", "drive_search", "health", "profile_get",
    "storage_get", "devices.list", "household.members", "share_list", "pending_list", "file_read", "file.ticket", "access_check", "upload_status",
    "network.list", "network.browse", "network.read", "network.preview", "network.previews", "thumbnails", "drive_download", "network.download", "network.download_status", "video.convert_failures"].includes(op);
}
// upload_complete imports the received file before it answers. The node waits
// up to two minutes for that import, then answers that the file is staged, so
// the browser allows what the phones allow (600 s). With the ordinary 45 s a
// 268 MB video was reported failed although the node had already accepted it.
const UPLOAD_COMPLETE_TIMEOUT = 600_000;
// `binaryChunk` sends the chunk as a binary argument beside the packet instead
// of base64 inside it, which made a 4 MiB chunk a 7.5 MB request. The signed
// body names its SHA-256. Only a node that advertised `binary_chunks` in its
// upload_begin reply understands that.
export async function householdCall<T = Record<string, unknown>>(op: string, values: Record<string, string> = {}, chunk?: Uint8Array, binaryChunk = false, signal?: AbortSignal): Promise<T> {
  startNodeConnection();
  try { return await nodeRequest(readOnlyNodeOperation(op), () => householdCallOnce<T>(op,values,chunk,binaryChunk,signal)) }
  catch(error){if(error instanceof ContentChanged && ["identity.get","content.state"].includes(op))return householdCallOnce<T>(op,values,chunk,binaryChunk,signal);throw error}
}
async function householdCallOnce<T>(op:string,values:Record<string,string>,chunk?:Uint8Array,binaryChunk=false,signal?:AbortSignal,refreshEndpoint=true):Promise<T> {
  signal?.throwIfAborted();
  const current = saved;
  if (!current) throw new Error(t("Pair this browser from your mobile app first."));
  if (current.binding && current.expiresAt && current.expiresAt <= Date.now()) {
    // Another tab may have used the same session while this tab was asleep.
    const latest = await storedSession("read");
    if (latest?.publicKey === current.publicKey && latest.expiresAt && latest.expiresAt > Date.now()) current.expiresAt = latest.expiresAt;
    else { await forgetHouseholdDevice(); throw new HouseholdSessionEnded(); }
  }
  const endpoint = new URL(current.invitation.endpoint);
  if (current.invitation.transport !== "leither" && (endpoint.protocol !== "https:" || endpoint.origin !== location.origin)) throw new Error(t("Open this household’s secure address before importing its invitation."));
  const sent=householdGeneration();
  if(values.content_generation!==undefined&&values.content_generation!==sent)throw new ContentChanged();
  values={...values,content_generation:sent,operation_id:values.operation_id??householdNonce()};
  const body: Record<string, unknown> = { op, values, node_id: current.invitation.node_id, nonce: householdNonce(), time: Math.floor(Date.now() / 1000) };
  if (chunk && current.invitation.transport === "leither" && binaryChunk) body.chunk_sha256 = base64url(sha256(chunk));
  else if (chunk) {
    let binary = ""; for (let offset = 0; offset < chunk.length; offset += 16384) binary += String.fromCharCode(...chunk.subarray(offset, offset + 16384));
    body.chunk = btoa(binary);
  }
  const raw = JSON.stringify(body);
  const signature = ed25519.sign(new TextEncoder().encode(`lifedrive-request/v1\n${raw}`), current.privateKey);
  if (current.invitation.transport === "leither") {
    await useNode(current.invitation.node_id);
    const sealed = sealHousehold(current.invitation.node_id,current.invitation.transport_key??"",{body:raw,device_key:current.publicKey,signature:base64url(signature)});
    let reply: {nonce:string;data:string};
    try { reply = await runPublic<{nonce:string;data:string}>("household_request", {packet:sealed.packet}, body.chunk_sha256&&chunk?[chunk]:[], signal, nodeCallPriority(op), readOnlyNodeOperation(op), op==="upload_complete"?UPLOAD_COMPLETE_TIMEOUT:undefined); }
    catch (error) {
      // The node's IP changes over time, and this session keeps the address it
      // resolved when it started. Once the node has moved, nothing answers at the
      // old address, or something else does. Which one is asked of the address,
      // not judged from the failure: the node's own LifeDrive can fail after
      // carrying a request out, and resending that would repeat it.
      if (signal?.aborted || !refreshEndpoint) throw error;
      const answering = await whoAnswersAtNode();
      if (answering === "node") throw error;
      if (error instanceof NodeTransportError) {
        // Nothing answered, so the node may have the request: refresh the
        // address, as the phones retire theirs, but leave any retry to
        // nodeRequest, which repeats reads only.
        await refreshNode().catch(() => undefined);
        throw error;
      }
      // Another machine answered: the request never reached this node, so it
      // goes once more, newly signed, to the node's rediscovered address.
      if (answering !== "other") throw error;
      await refreshNode();
      return householdCallOnce<T>(op, values, chunk, binaryChunk, signal, false);
    }
    // A reply that opens with this device's key came from this node, so its
    // refusals are the node's own.
    return acceptResponse<T>(current, sealed.open(reply), sent);
  }
  let response: Response;
  try { response = await fetch(`${endpoint.origin}/v1/request`, { method: "POST", credentials: "omit", redirect: "error", cache: "no-store",
    headers: { "Content-Type": "application/json", "X-LifeDrive-Key": current.publicKey, "X-LifeDrive-Signature": base64url(new Uint8Array(signature)) }, body: raw, signal: signal ? AbortSignal.any([signal, AbortSignal.timeout(60000)]) : AbortSignal.timeout(60000) }); }
  catch (error) { if (signal?.aborted) throw signal.reason; throw new NodeTransportError(String(error)); }
  nodeResponded(householdScope());
  const result = await response.json();
  if (!response.ok) result.success = false;
  return acceptResponse<T>(current, result, sent);
}
export async function pairHousehold(text: string, label: string) {
  if (text.length > 65536) throw new Error(t("Invitation is too large."));
  const invitation = JSON.parse(text) as Invitation;
  if (invitation.type !== "lifedrive-user-identity" || invitation.version !== 1 || !invitation.request_id || !invitation.secret || !invitation.node_id) throw new Error(t("Use Add my device in the mobile app to create this invitation."));
  const endpoint = new URL(invitation.endpoint);
  if (invitation.app_id !== LIFEDRIVE_APP_ID || (invitation.transport !== "leither" && (endpoint.protocol !== "https:" || endpoint.origin !== location.origin)) || endpoint.username || endpoint.password || endpoint.search || endpoint.hash) throw new Error(t("Open the secure address shown in the invitation, then import it there."));
  if (!saved) await loadHousehold();
  if (!saved || saved.invitation.request_id !== invitation.request_id) {
    const privateKey = ed25519.utils.randomSecretKey();
    saved = { privateKey, publicKey: base64url(ed25519.getPublicKey(privateKey)), invitation };
    await store(saved);
  }
  const response = await householdCall<Record<string, unknown>>("devices.request_binding", { request_id: invitation.request_id, secret: invitation.secret, label, platform: "browser" });
  if (response.user_id) { saved.binding = response as HouseholdBinding; await store(saved); }
  return response;
}
export async function finishHouseholdBinding() {
  if (!saved) throw new Error(t("Import an invitation first."));
  const result = await householdCall<HouseholdBinding & { status?: string; verification_code?: string }>("devices.binding_status", { request_id: saved.invitation.request_id });
  if (result.user_id) { saved.binding = result; await store(saved); }
  return result;
}
// One ticket per file, held while the node still honours it. Each ticket is a
// signed request and the node fsyncs its nonce journal for every one, so a
// video that minted one per range paid more for tickets than for bytes.
const tickets=new Map<string,{url:string;at:number}>();
const ticketLife=240_000;
export async function householdFile(path: string, area: "files" | "backups" = "files") {
  const key=`${householdScope()}:${householdGeneration()}:${area}:${path}`;
  const held=tickets.get(key);
  if(held&&Date.now()-held.at<ticketLife)return held.url;
  const result = await householdCall<{url?:string;ticket?:string}>("file.ticket", {path, storage_area: area});
  let url=result.url;
  if(!url){
    if(!result.ticket)throw new Error(t("No file ticket returned"));
    const query=new URLSearchParams({aid:LIFEDRIVE_APP_ID,ver:"last",entry:"household_file",ticket:result.ticket});
    url=`${nodeUrl()}/entry?${query}`;
  }
  if(tickets.size>64)tickets.clear();
  tickets.set(key,{url,at:Date.now()});
  return url;
}
