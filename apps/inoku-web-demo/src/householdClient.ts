// Browser keys live only in this page. Native devices keep their own keys.
import { sealHousehold } from "./householdTransport";
import { ed25519 } from "@noble/curves/ed25519.js";
import { useNode, nodeUrl, LIFEDRIVE_APP_ID } from "./leitherRuntime";
import { runPublic } from "./leitherClient";
export type HouseholdBinding = { user_id: string; device_id: string; node_id: string; endpoint: string; drive_mid: string; identity_mid: string; display_name: string; administrator: boolean; manage_devices: boolean };
export type Invitation = { type: string; transport?: string; transport_key?: string; version: number; request_id: string; secret: string; node_id: string; endpoint: string; app_id: string; expires: number };
type Saved = { privateKey: Uint8Array; publicKey: string; invitation: Invitation; binding?: HouseholdBinding };
let saved: Saved | undefined;
function base64url(bytes: Uint8Array) { let binary="";for(let i=0;i<bytes.length;i+=8192)binary+=String.fromCharCode(...bytes.subarray(i,i+8192));return btoa(binary).replaceAll("+","-").replaceAll("/","_").replace(/=+$/,""); }
export function householdNonce() { return base64url(crypto.getRandomValues(new Uint8Array(32))); }
async function store(_value?: Saved) { /* No persistent browser device key. */ }
export async function loadHousehold() { return saved?.binding; }
export async function forgetHouseholdDevice() { saved?.privateKey.fill(0); saved=undefined; }
export async function householdCall<T = Record<string, unknown>>(op: string, values: Record<string, string> = {}, chunk?: Uint8Array): Promise<T> {
  if (!saved) throw new Error("Import a user invitation from your mobile app first.");
  const endpoint = new URL(saved.invitation.endpoint);
  if (saved.invitation.transport !== "leither" && (endpoint.protocol !== "https:" || endpoint.origin !== location.origin)) throw new Error("Open this household’s secure address before importing its invitation.");
  const body: Record<string, unknown> = { op, values, node_id: saved.invitation.node_id, nonce: householdNonce(), time: Math.floor(Date.now() / 1000) };
  if (chunk) {
    let binary = ""; for (let offset = 0; offset < chunk.length; offset += 16384) binary += String.fromCharCode(...chunk.subarray(offset, offset + 16384));
    body.chunk = btoa(binary);
  }
  const raw = JSON.stringify(body);
  const signature = ed25519.sign(new TextEncoder().encode(`lifedrive-request/v1\n${raw}`), saved.privateKey);
  if (saved.invitation.transport === "leither") {
    await useNode(saved.invitation.node_id);
    const sealed = sealHousehold(saved.invitation.node_id,saved.invitation.transport_key??"",{body:raw,device_key:saved.publicKey,signature:base64url(signature)});
    const result=sealed.open(await runPublic<{nonce:string;data:string}>("household_request", {packet:sealed.packet}));
    if(result.success!==true)throw new Error(result.error?.code||"The node refused this request.");
    return result.data as T;
  }
  const response = await fetch(`${endpoint.origin}/v1/request`, { method: "POST", credentials: "omit", redirect: "error", cache: "no-store",
    headers: { "Content-Type": "application/json", "X-LifeDrive-Key": saved.publicKey, "X-LifeDrive-Signature": base64url(new Uint8Array(signature)) }, body: raw });
  const result = await response.json();
  if (!response.ok || result.success !== true) throw new Error(result.error?.code || "The household node could not complete this request.");
  return result.data as T;
}
export async function pairHousehold(text: string, label: string) {
  if (text.length > 65536) throw new Error("Invitation is too large.");
  const invitation = JSON.parse(text) as Invitation;
  if (invitation.type !== "lifedrive-user-identity" || invitation.version !== 1 || !invitation.request_id || !invitation.secret || !invitation.node_id) throw new Error("Use Add my device in the mobile app to create this invitation.");
  const endpoint = new URL(invitation.endpoint);
  if (invitation.app_id !== LIFEDRIVE_APP_ID || (invitation.transport !== "leither" && (endpoint.protocol !== "https:" || endpoint.origin !== location.origin)) || endpoint.username || endpoint.password || endpoint.search || endpoint.hash) throw new Error("Open the secure address shown in the invitation, then import it there.");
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
  if (!saved) throw new Error("Import an invitation first.");
  const result = await householdCall<HouseholdBinding & { status?: string; verification_code?: string }>("devices.binding_status", { request_id: saved.invitation.request_id });
  if (result.user_id) { saved.binding = result; await store(saved); }
  return result;
}
export async function householdFile(path: string) {
  const result = await householdCall<{url?:string;ticket?:string}>("file.ticket", {path});
  if(result.url)return result.url;
  if(!result.ticket)throw new Error("No file ticket returned");
  const query=new URLSearchParams({aid:LIFEDRIVE_APP_ID,ver:"last",entry:"household_file",ticket:result.ticket});
  return `${nodeUrl()}/entry?${query}`;
}
