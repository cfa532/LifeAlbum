// Shared (SMB) drives are read by the node, so a browser browses, previews and downloads them
// through the same signed household requests as a phone. Connections are created, renamed and
// removed only from a native app: the node refuses that to a browser.
import { t } from "./i18n";
import { householdCall } from "./householdClient";
import { parseNodeThumbnail, requestThumbnail, type NodeThumbnail } from "./thumbnails";

export type NetworkDrive = { id: string; name: string; host: string; share: string; added_at: number };
export type NetworkEntry = { name: string; path: string; folder: boolean; size: number; version: string };

// The node's version is size:modification-time-in-nanoseconds.
export function modifiedAt(entry: NetworkEntry): number { return Number(entry.version.split(":")[1] ?? 0) / 1e6; }

export async function listNetworkDrives(): Promise<NetworkDrive[]> {
  const result = await householdCall<{ drives?: NetworkDrive[] }>("network.list");
  if (!Array.isArray(result.drives)) throw new Error(t("The node refused this request."));
  return [...result.drives].sort((a, b) => (b.added_at - a.added_at) || a.name.localeCompare(b.name));
}

export async function browseNetwork(drive: NetworkDrive, path: string): Promise<NetworkEntry[]> {
  const result = await householdCall<{ entries?: NetworkEntry[] }>("network.browse", { id: drive.id, path });
  if (!Array.isArray(result.entries)) throw new Error(t("Cannot list this folder."));
  return result.entries.filter(entry => !entry.name.startsWith(".")).map(entry => ({ ...entry, size: Number(entry.size) || 0 }));
}

// The node's thumbnail for a photo or video: asked together with the other covers on screen.
export function networkThumbnail(drive: NetworkDrive, entry: NetworkEntry): Promise<NodeThumbnail> {
  const items = (list: { path: string; contentID: string }[]) => JSON.stringify(list.map(item => ({ path: item.path, content_id: item.contentID, version: item.contentID })));
  return requestThumbnail(`network:${drive.id}`, { path: entry.path, contentID: entry.version },
    async list => (await householdCall<{ thumbnails?: never[] }>("network.previews", { id: drive.id, items: items(list) })).thumbnails ?? [],
    async item => {
      const row = await householdCall<Record<string, never>>("network.preview", { id: drive.id, path: item.path, version: item.contentID });
      return parseNodeThumbnail(row);
    });
}

const CHUNK = 524288, IN_FLIGHT = 4;
function bytes(data: string) { const binary = atob(data); const out = new Uint8Array(binary.length); for (let i = 0; i < binary.length; i++) out[i] = binary.charCodeAt(i); return out; }

// The whole file, read in 512 KiB ranges with a few in flight. Each range names the file's version,
// so a file that changes meanwhile fails rather than mixing two versions.
export async function readNetworkFile(drive: NetworkDrive, entry: NetworkEntry, progress: (done: number, total: number) => void, signal?: AbortSignal): Promise<Blob> {
  const total = entry.size, count = Math.ceil(total / CHUNK), parts: Uint8Array[] = new Array(count);
  let next = 0, done = 0;
  async function worker() {
    while (next < count) {
      signal?.throwIfAborted();
      const index = next++, offset = index * CHUNK, length = Math.min(CHUNK, total - offset);
      const reply = await householdCall<{ data?: string; size?: number }>("network.read", { id: drive.id, path: entry.path, version: entry.version, offset: String(offset), count: String(length) }, undefined, false, signal);
      const part = reply.data ? bytes(reply.data) : new Uint8Array();
      if (Number(reply.size) !== total || part.length !== length) throw new Error(t("The file changed. Refresh the folder and download again."));
      parts[index] = part; done += part.length; progress(done, total);
    }
  }
  progress(0, total);
  await Promise.all(Array.from({ length: Math.min(IN_FLIGHT, count) }, worker));
  return new Blob(parts as BlobPart[]);
}
