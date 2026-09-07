import { chacha20poly1305 } from "@noble/ciphers/chacha.js";
import { x25519 } from "@noble/curves/ed25519.js";
import { hkdf } from "@noble/hashes/hkdf.js";
import { sha256 } from "@noble/hashes/sha2.js";

// The browser's half of signing in by scanning a code with the phone.
// See docs/LIFEDRIVE_QR_LOGIN.md.
//
// Nothing here touches crypto.subtle, and nothing here is a long-lived key. The
// browser mints an ephemeral X25519 keypair, shows the public half in the code,
// and throws the pair away as soon as one passport has been opened with it. That
// is the whole reason this page no longer needs a secure origin: WebCrypto is
// what forced HTTPS, and getRandomValues -- which these libraries use -- works
// on an insecure origin.

export const QR_LOGIN_SCHEME = "lifedrive://qr-login/v1";

// Bound into the key derivation so a shared secret from this flow cannot be
// mistaken for one from any other.
const KDF_INFO = "lifedrive.qr-login/v1";

export type QRLoginRequest = {
  token: string;
  // What the phone scans. The endpoint travels with it because the phone has to
  // deposit on the same node the browser is polling, and a household node is
  // reached differently from inside the house than from outside it.
  payload: string;
  privateKey: Uint8Array;
};

// What the phone sealed. The identity travels inside the envelope rather than
// beside it: the hand-off record is readable by anyone, so a uid or a label
// stored in the clear would say who lives here to a passer-by, and a browser
// that trusted them would be trusting an unauthenticated field.
export type QRLoginPassport = {
  ppt: string;
  uid: string;
  label: string;
  publicUsername: string;
  nodeId: string;
};

function encodeBase64Url(bytes: Uint8Array): string {
  let binary = "";
  for (let offset = 0; offset < bytes.length; offset += 8192) {
    binary += String.fromCharCode(...bytes.subarray(offset, offset + 8192));
  }
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function decodeBase64Url(value: string): Uint8Array {
  const normalized = value.replace(/-/g, "+").replace(/_/g, "/");
  const padded = normalized + "=".repeat((4 - normalized.length % 4) % 4);
  let binary = "";
  try {
    binary = atob(padded);
  } catch {
    throw new Error("lifedrive.qr_login.invalid_payload");
  }
  return Uint8Array.from(binary, character => character.charCodeAt(0));
}

// The same token shape the share registry validates, and generated the same way:
// 24 random bytes, base64url, no padding.
function freshToken(): string {
  return encodeBase64Url(crypto.getRandomValues(new Uint8Array(24)));
}

// One derivation, written once and mirrored by the phone. Salting with both
// public keys binds the secret to this exact pair, and the token is the AEAD's
// associated data so a sealed envelope cannot be replayed under another token.
function envelopeKey(shared: Uint8Array, browserPublicKey: Uint8Array, senderPublicKey: Uint8Array): Uint8Array {
  const salt = new Uint8Array(browserPublicKey.length + senderPublicKey.length);
  salt.set(browserPublicKey);
  salt.set(senderPublicKey, browserPublicKey.length);
  return hkdf(sha256, shared, salt, new TextEncoder().encode(KDF_INFO), 32);
}

// createQRLoginRequest draws what the phone will scan.
//
// nodeId names the household so the phone can refuse a code for a LifeDrive it
// does not hold the key to; endpoint is the address the browser itself reached
// that node on, so the phone deposits where the browser is listening.
export function createQRLoginRequest(nodeId: string, endpoint: string): QRLoginRequest {
  const privateKey = x25519.utils.randomSecretKey();
  const publicKey = x25519.getPublicKey(privateKey);
  const token = freshToken();
  const query = new URLSearchParams({ t: token, k: encodeBase64Url(publicKey), n: nodeId, e: endpoint });
  return { token, payload: `${QR_LOGIN_SCHEME}?${query.toString()}`, privateKey };
}

// openSealedPassport decrypts one deposited envelope.
//
// The layout is the sender's ephemeral public key, a nonce, then the sealed
// passport: 32 + 12 + ciphertext. A wrong key, a tampered envelope or a
// mismatched token all fail here as one error, because to this browser they are
// the same event -- something that is not the passport it asked for.
export function openSealedPassport(sealed: string, privateKey: Uint8Array, token: string): QRLoginPassport {
  const envelope = decodeBase64Url(sealed);
  if (envelope.length <= 44) throw new Error("lifedrive.qr_login.invalid_payload");
  const senderPublicKey = envelope.subarray(0, 32);
  const nonce = envelope.subarray(32, 44);
  const ciphertext = envelope.subarray(44);
  const shared = x25519.getSharedSecret(privateKey, senderPublicKey);
  const key = envelopeKey(shared, x25519.getPublicKey(privateKey), senderPublicKey);
  let plaintext: Uint8Array;
  try {
    plaintext = chacha20poly1305(key, nonce, new TextEncoder().encode(token)).decrypt(ciphertext);
  } catch {
    throw new Error("lifedrive.qr_login.invalid_payload");
  } finally {
    shared.fill(0);
    key.fill(0);
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(new TextDecoder().decode(plaintext));
  } catch {
    throw new Error("lifedrive.qr_login.invalid_payload");
  } finally {
    plaintext.fill(0);
  }
  return parseSealedPassport(parsed);
}

function parseSealedPassport(value: unknown): QRLoginPassport {
  const record = value && typeof value === "object" ? value as Record<string, unknown> : null;
  const ppt = typeof record?.ppt === "string" ? record.ppt : "";
  const uid = typeof record?.uid === "string" ? record.uid : "";
  const label = typeof record?.label === "string" ? record.label.trim() : "";
  const publicUsername = typeof record?.public_username === "string" ? record.public_username.trim() : "";
  const nodeId = typeof record?.node_id === "string" ? record.node_id : "";
  // The passport is handed straight to LoginWithPPT, and the uid is what the
  // reply is checked against, so both are required. The rest is display.
  if (!ppt || ppt.length > 8192 || !/^[A-Za-z0-9_-]{27}$/.test(uid)) {
    throw new Error("lifedrive.qr_login.invalid_payload");
  }
  return { ppt, uid, label, publicUsername, nodeId };
}
