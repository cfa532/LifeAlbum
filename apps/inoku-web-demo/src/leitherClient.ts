import hprose from "hprose-html5";
import { LIFEDRIVE_APP_ID } from "./driveStorage";

const API_VERSION = "v1";
const COMPATIBILITY_GRANT = "inoku-private-development-v1";
const GEN8_PRIVATE_NODE = "http://192.168.99.1:8002";
const MAX_CHUNK = 524288;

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

type UploadSession = {
  upload_id: string;
  target_path: string;
  parent_path: string;
  chunk_size: number;
};

// Phase I development target. This intentionally bypasses node discovery until
// the restricted public gateway and production identity flow are available.
export const LEITHER_NODE_URL = GEN8_PRIVATE_NODE;

let rpcClient: ReturnType<typeof hprose.Client.create> | null = null;

function client() {
  if (!rpcClient) {
    rpcClient = hprose.Client.create(`${LEITHER_NODE_URL}/webapi/`, ["RunMApp"]);
    rpcClient.timeout = 45000;
  }
  return rpcClient;
}

function requestId() {
  return `web_${Date.now()}_${crypto.randomUUID()}`;
}

async function run<T>(entry: string, values: Record<string, unknown> = {}, args: unknown[] = []): Promise<T> {
  const request = {
    aid: LIFEDRIVE_APP_ID,
    ver: "last",
    api_version: API_VERSION,
    request_id: requestId(),
    compatibility_grant: COMPATIBILITY_GRANT,
    ...values,
  };
  const envelope = (await client().RunMApp(entry, request, args)) as Envelope<T>;
  if (!envelope || envelope.success !== true || envelope.data === undefined) {
    const details = envelope?.error?.details as { stage?: string } | undefined;
    throw new Error([envelope?.error?.code || "lifedrive.remote.unavailable", details?.stage].filter(Boolean).join(" · "));
  }
  return envelope.data;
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
  let session: UploadSession | null = null;
  try {
    session = await run<UploadSession>("upload_begin", {
      parent_path: item.parentPath,
      name: file.name,
      size: file.size,
      mime_type: file.type || "application/octet-stream",
      kind: item.kind,
    });

    const chunkSize = Math.min(MAX_CHUNK, Number(session.chunk_size) || MAX_CHUNK);
    let offset = 0;
    while (offset < file.size) {
      const bytes = new Uint8Array(await file.slice(offset, offset + chunkSize).arrayBuffer());
      const result = await run<{ next_offset: number }>("upload_write", {
        upload_id: session.upload_id,
        offset,
      }, [bytes]);
      offset = Number(result.next_offset);
      if (!Number.isFinite(offset) || offset <= 0) throw new Error("lifedrive.upload.invalid_offset");
      onProgress?.(Math.max(1, Math.round((offset / Math.max(1, file.size)) * 95)));
    }

    const completed = await run<{ object: RemoteObject }>("upload_complete", {
      upload_id: session.upload_id,
      target_path: session.target_path,
      size: file.size,
      mime_type: file.type || "application/octet-stream",
      kind: item.kind,
    });
    onProgress?.(100);
    return completed.object;
  } catch (error) {
    if (session) {
      try { await run("upload_abort", { upload_id: session.upload_id }); } catch { /* best-effort handle cleanup */ }
    }
    throw error;
  }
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
      count: Math.min(MAX_CHUNK, object.plaintext_size - offset),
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
