const AUTH_DB_NAME = "lifedrive-device-auth-v1";
const AUTH_STORE_NAME = "device-identities";
const IDENTITY_FILE_TYPE = "lifedrive-device-identity";

export type DeviceIdentityMetadata = {
  appId: string;
  uid: string;
  label: string;
  publicUsername: string;
  nodeId?: string;
  keyType: "sodiumv2";
};

type DeviceIdentityRecord = DeviceIdentityMetadata & {
  id: string;
  version: 1;
  signerInfo: string;
  privateKey: CryptoKey;
  installedAt: string;
};

type IdentityBundle = {
  type?: unknown;
  version?: unknown;
  app_id?: unknown;
  uid?: unknown;
  label?: unknown;
  public_username?: unknown;
  key_type?: unknown;
  public_key?: unknown;
  private_key?: unknown;
  signer_info?: unknown;
  node_id?: unknown;
};

type ParsedIdentityBundle = {
  type: typeof IDENTITY_FILE_TYPE;
  version: 1;
  app_id: string;
  uid: string;
  label: string;
  public_username: string;
  key_type: "sodiumv2";
  public_key: string;
  private_key: string;
  signer_info: string;
  // The node this household's drive lives on. Written by lifeDrive-owner.sh,
  // which runs on that node and reads its own id. Optional because identities
  // issued before node-id routing do not carry it.
  node_id?: string;
};

function authDatabase(): Promise<IDBDatabase> {
  return new Promise((resolve, reject) => {
    const request = indexedDB.open(AUTH_DB_NAME, 1);
    request.onupgradeneeded = () => {
      if (!request.result.objectStoreNames.contains(AUTH_STORE_NAME)) {
        request.result.createObjectStore(AUTH_STORE_NAME, { keyPath: "id" });
      }
    };
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error ?? new Error("lifedrive.auth.device_storage_unavailable"));
  });
}

function transact<T>(mode: IDBTransactionMode, action: (store: IDBObjectStore) => IDBRequest<T>): Promise<T> {
  return authDatabase().then(database => new Promise<T>((resolve, reject) => {
    const transaction = database.transaction(AUTH_STORE_NAME, mode);
    const request = action(transaction.objectStore(AUTH_STORE_NAME));
    let result!: T;
    request.onsuccess = () => { result = request.result; };
    request.onerror = () => reject(request.error ?? new Error("lifedrive.auth.device_storage_failed"));
    transaction.oncomplete = () => {
      database.close();
      resolve(result);
    };
    transaction.onerror = () => {
      database.close();
      reject(transaction.error ?? new Error("lifedrive.auth.device_storage_failed"));
    };
  }));
}

function decodeBase64Url(value: string): Uint8Array {
  const normalized = value.replace(/-/g, "+").replace(/_/g, "/");
  const padded = normalized + "=".repeat((4 - normalized.length % 4) % 4);
  let binary = "";
  try {
    binary = atob(padded);
  } catch {
    throw new Error("lifedrive.auth.invalid_identity_file");
  }
  return Uint8Array.from(binary, character => character.charCodeAt(0));
}

function encodeBase64(value: ArrayBuffer): string {
  const bytes = new Uint8Array(value);
  let binary = "";
  for (let offset = 0; offset < bytes.length; offset += 8192) {
    binary += String.fromCharCode(...bytes.subarray(offset, offset + 8192));
  }
  return btoa(binary);
}

function parseIdentityBundle(value: unknown): ParsedIdentityBundle {
  if (!value || typeof value !== "object") throw new Error("lifedrive.auth.invalid_identity_file");
  const bundle = value as IdentityBundle;
  if (bundle.type !== IDENTITY_FILE_TYPE || bundle.version !== 1 || bundle.key_type !== "sodiumv2" ||
      typeof bundle.app_id !== "string" || !/^[A-Za-z0-9_-]{8,256}$/.test(bundle.app_id) ||
      typeof bundle.uid !== "string" || !/^[A-Za-z0-9_-]{27}$/.test(bundle.uid) ||
      typeof bundle.label !== "string" || !bundle.label.trim() || bundle.label.length > 80 || /[\r\n\t]/.test(bundle.label) ||
      typeof bundle.public_username !== "string" || !/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(bundle.public_username) ||
      typeof bundle.public_key !== "string" || !/^[A-Za-z0-9_-]{43}$/.test(bundle.public_key) ||
      typeof bundle.private_key !== "string" || !/^(?:[A-Za-z0-9_-]{43}|[A-Za-z0-9_-]{86})$/.test(bundle.private_key) ||
      typeof bundle.signer_info !== "string" || !bundle.signer_info ||
      (bundle.node_id !== undefined && (typeof bundle.node_id !== "string" || !/^[A-Za-z0-9_-]{27}$/.test(bundle.node_id)))) {
    throw new Error("lifedrive.auth.invalid_identity_file");
  }
  return bundle as ParsedIdentityBundle;
}

function isSigningKey(value: unknown): value is CryptoKey {
  if (!value || typeof value !== "object") return false;
  const key = value as CryptoKey;
  return key.type === "private" && key.extractable === false && key.algorithm?.name === "Ed25519" && key.usages?.includes("sign");
}

async function importPrivateKey(encoded: string, encodedPublicKey: string): Promise<CryptoKey> {
  const secret = decodeBase64Url(encoded);
  const publicKeyBytes = decodeBase64Url(encodedPublicKey);
  if (secret.length !== 64 && secret.length !== 32) throw new Error("lifedrive.auth.invalid_identity_file");
  if (publicKeyBytes.length !== 32) throw new Error("lifedrive.auth.invalid_identity_file");
  const seed = secret.subarray(0, 32);
  // RFC 8410 PKCS#8 prefix for a raw 32-byte Ed25519 seed.
  const prefix = Uint8Array.from([0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20]);
  const pkcs8 = new Uint8Array(prefix.length + seed.length);
  pkcs8.set(prefix);
  pkcs8.set(seed, prefix.length);
  const challenge = crypto.getRandomValues(new Uint8Array(32));
  try {
    const privateKey = await crypto.subtle.importKey("pkcs8", pkcs8, { name: "Ed25519" }, false, ["sign"]);
    const publicKey = await crypto.subtle.importKey("raw", publicKeyBytes.buffer as ArrayBuffer, { name: "Ed25519" }, false, ["verify"]);
    const signature = await crypto.subtle.sign({ name: "Ed25519" }, privateKey, challenge);
    if (!await crypto.subtle.verify({ name: "Ed25519" }, publicKey, signature, challenge)) {
      throw new Error("lifedrive.auth.invalid_identity_file");
    }
    return privateKey;
  } catch (error) {
    if (error instanceof Error && error.message === "lifedrive.auth.invalid_identity_file") throw error;
    throw new Error("lifedrive.auth.ed25519_unavailable");
  } finally {
    seed.fill(0);
    secret.fill(0);
    publicKeyBytes.fill(0);
    pkcs8.fill(0);
    challenge.fill(0);
  }
}

function utcTimestamp(value: Date): string {
  const component = (number: number) => String(number).padStart(2, "0");
  return `${value.getUTCFullYear()}${component(value.getUTCMonth() + 1)}${component(value.getUTCDate())}${component(value.getUTCHours())}${component(value.getUTCMinutes())}${component(value.getUTCSeconds())}UTC`;
}

export async function installDeviceIdentity(file: File, expectedAppId: string): Promise<DeviceIdentityMetadata> {
  if (file.size <= 0 || file.size > 64 * 1024) throw new Error("lifedrive.auth.invalid_identity_file");
  return installPastedDeviceIdentity(await file.text(), expectedAppId);
}

// The identity is created on the node, which is often a headless server the
// owner reaches over SSH from the very machine they are pairing. Retyping a
// file transfer is the hardest step of setup for someone who does not use scp,
// so the same bundle may be pasted as text. It goes through this one path, so
// pasted and chosen files are validated identically.
export async function installPastedDeviceIdentity(text: string, expectedAppId: string): Promise<DeviceIdentityMetadata> {
  const trimmed = text.trim();
  if (!trimmed || trimmed.length > 64 * 1024) throw new Error("lifedrive.auth.invalid_identity_file");
  let parsed: unknown;
  try {
    parsed = JSON.parse(trimmed);
  } catch {
    throw new Error("lifedrive.auth.invalid_identity_file");
  }
  const bundle = parseIdentityBundle(parsed);
  if (bundle.app_id !== expectedAppId) throw new Error("lifedrive.auth.wrong_lifedrive_identity");
  const privateKey = await importPrivateKey(bundle.private_key, bundle.public_key);
  const record: DeviceIdentityRecord = {
    id: expectedAppId,
    version: 1,
    appId: bundle.app_id,
    uid: bundle.uid,
    label: bundle.label.trim(),
    publicUsername: bundle.public_username.trim(),
    nodeId: typeof bundle.node_id === "string" ? bundle.node_id : "",
    keyType: "sodiumv2",
    signerInfo: bundle.signer_info,
    privateKey,
    installedAt: new Date().toISOString(),
  };
  await transact("readwrite", store => store.put(record));
  return { appId: record.appId, uid: record.uid, label: record.label, publicUsername: record.publicUsername, nodeId: record.nodeId ?? "", keyType: record.keyType };
}

export async function loadDeviceIdentity(expectedAppId: string): Promise<DeviceIdentityMetadata | null> {
  const record = await transact<DeviceIdentityRecord | undefined>("readonly", store => store.get(expectedAppId));
  if (!record || record.version !== 1 || record.appId !== expectedAppId || record.keyType !== "sodiumv2" || !isSigningKey(record.privateKey)) return null;
  return { appId: record.appId, uid: record.uid, label: record.label, publicUsername: record.publicUsername, nodeId: record.nodeId ?? "", keyType: record.keyType };
}

export async function removeDeviceIdentity(appId: string): Promise<void> {
  await transact("readwrite", store => store.delete(appId));
}

export async function createDeviceLoginPPT(expectedAppId: string, periodMinutes = 15): Promise<{ ppt: string; identity: DeviceIdentityMetadata }> {
  if (!Number.isInteger(periodMinutes) || periodMinutes < 1 || periodMinutes > 60) throw new Error("lifedrive.auth.invalid_ppt_period");
  const record = await transact<DeviceIdentityRecord | undefined>("readonly", store => store.get(expectedAppId));
  if (!record || record.version !== 1 || record.appId !== expectedAppId || record.keyType !== "sodiumv2" || !isSigningKey(record.privateKey)) {
    throw new Error("lifedrive.auth.device_identity_required");
  }
  const signTime = new Date();
  const endTime = new Date(signTime.getTime() + periodMinutes * 60_000);
  const data = `CertFor=Self;EndTime=${utcTimestamp(endTime)};SignTime=${utcTimestamp(signTime)};`;
  let signature: ArrayBuffer;
  try {
    signature = await crypto.subtle.sign({ name: "Ed25519" }, record.privateKey, new TextEncoder().encode(data));
  } catch {
    throw new Error("lifedrive.auth.ppt_signing_failed");
  }
  return {
    ppt: JSON.stringify({
      Signature: encodeBase64(signature),
      SignerID: record.uid,
      SignerInfo: record.signerInfo,
      KeyType: record.keyType,
      Version: 1,
      Data: data,
    }),
    identity: { appId: record.appId, uid: record.uid, label: record.label, publicUsername: record.publicUsername, nodeId: record.nodeId ?? "", keyType: record.keyType },
  };
}
