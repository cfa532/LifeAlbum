// Household requests prove a distinct device key. No Leither author SID or
// phone passport is stored here, and the key is non-extractable in IndexedDB.
export type HouseholdBinding = { user_id: string; device_id: string; node_id: string; endpoint: string; drive_mid: string; identity_mid: string; display_name: string; administrator: boolean; manage_devices: boolean };
export type Invitation = { type: string; version: number; request_id: string; secret: string; node_id: string; endpoint: string; app_id: string; expires: number };
type Saved = { privateKey: CryptoKey; publicKey: string; invitation: Invitation; binding?: HouseholdBinding };
const dbName = "lifedrive-household-v1";
let saved: Saved | undefined;

function base64url(bytes: Uint8Array) { return btoa(String.fromCharCode(...bytes)).replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, ""); }
function database(): Promise<IDBDatabase> {
  return new Promise((resolve, reject) => {
    const request = indexedDB.open(dbName, 1);
    request.onupgradeneeded = () => request.result.createObjectStore("device");
    request.onsuccess = () => resolve(request.result); request.onerror = () => reject(request.error);
  });
}
async function store(value?: Saved) {
  const db = await database();
  try { await new Promise<void>((resolve, reject) => {
    const tx = db.transaction("device", "readwrite");
    if (value) tx.objectStore("device").put(value, "current"); else tx.objectStore("device").delete("current");
    tx.oncomplete = () => resolve(); tx.onerror = () => reject(tx.error); tx.onabort = () => reject(tx.error);
  }); } finally { db.close(); }
}
export async function loadHousehold() {
  const db = await database();
  try { saved = await new Promise<Saved | undefined>((resolve, reject) => {
    const request = db.transaction("device").objectStore("device").get("current");
    request.onsuccess = () => resolve(request.result); request.onerror = () => reject(request.error);
  }); return saved?.binding; } finally { db.close(); }
}
export async function forgetHouseholdDevice() { await store(); saved = undefined; }
export async function householdCall<T = Record<string, unknown>>(op: string, values: Record<string, string> = {}, chunk?: Uint8Array): Promise<T> {
  if (!saved) throw new Error("Import a user invitation from your mobile app first.");
  const endpoint = new URL(saved.invitation.endpoint);
  if (endpoint.protocol !== "https:" || endpoint.origin !== location.origin) throw new Error("Open this household’s secure address before importing its invitation.");
  const body: Record<string, unknown> = { op, values, node_id: saved.invitation.node_id, nonce: crypto.randomUUID(), time: Math.floor(Date.now() / 1000) };
  if (chunk) {
    let binary = ""; for (let offset = 0; offset < chunk.length; offset += 16384) binary += String.fromCharCode(...chunk.subarray(offset, offset + 16384));
    body.chunk = btoa(binary);
  }
  const raw = JSON.stringify(body);
  const signature = await crypto.subtle.sign("Ed25519", saved.privateKey, new TextEncoder().encode(`lifedrive-request/v1\n${raw}`));
  const response = await fetch(`${endpoint.origin}/v1/request`, { method: "POST", credentials: "omit", redirect: "error", cache: "no-store",
    headers: { "Content-Type": "application/json", "X-LifeDrive-Key": saved.publicKey, "X-LifeDrive-Signature": base64url(new Uint8Array(signature)) }, body: raw });
  const result = await response.json();
  if (!response.ok || result.success !== true) throw new Error(result.error?.code || "The household node could not complete this request.");
  return result.data as T;
}
export async function pairHousehold(text: string, label: string) {
  if (!isSecureContext) throw new Error("Open the node’s HTTPS address to bind this browser.");
  if (text.length > 65536) throw new Error("Invitation is too large.");
  const invitation = JSON.parse(text) as Invitation;
  if (invitation.type !== "lifedrive-user-identity" || invitation.version !== 1 || !invitation.request_id || !invitation.secret || !invitation.node_id) throw new Error("Use Add my device in the mobile app to create this invitation.");
  const endpoint = new URL(invitation.endpoint);
  if (endpoint.protocol !== "https:" || endpoint.origin !== location.origin || endpoint.username || endpoint.password || endpoint.search || endpoint.hash) throw new Error("Open the secure address shown in the invitation, then import it there.");
  if (!saved) await loadHousehold();
  if (!saved || saved.invitation.request_id !== invitation.request_id) {
    const keys = await crypto.subtle.generateKey("Ed25519", false, ["sign", "verify"]) as CryptoKeyPair;
    saved = { privateKey: keys.privateKey, publicKey: base64url(new Uint8Array(await crypto.subtle.exportKey("raw", keys.publicKey))), invitation };
    await store(saved);
  }
  const response = await householdCall<Record<string, unknown>>("devices.request_binding", { request_id: invitation.request_id, secret: invitation.secret, label, platform: "browser" });
  if (response.user_id) { saved.binding = response as HouseholdBinding; await store(saved); }
  return response;
}
export async function finishHouseholdBinding() {
  if (!saved) throw new Error("Import an invitation first.");
  const result = await householdCall<HouseholdBinding & { status?: string; verification_code?: string }>("devices.binding_status", { request_id: saved.invitation.request_id });
  if (result.user_id) { saved.binding = result; await store(saved); }
  return result;
}
export async function householdFile(path: string) { return (await householdCall<{ url: string }>("file.ticket", { path })).url; }
