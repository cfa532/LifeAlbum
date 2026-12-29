// Shared (SMB) drives are read by the node, so a browser browses, previews and downloads them
// through the same signed household requests as a phone. Connections are created, renamed and
// removed only from a native app: the node refuses that to a browser.
import { originalDate as listedOriginalDate, type FileDates } from "./fileDates";
import { t } from "./i18n";
import { householdCall, householdScope, householdGeneration } from "./householdClient";
import { nodeHTTPSDownloadOrigin, relayDownloadUrl } from "./leitherRuntime";
import { parseNodeThumbnail, requestThumbnail, type NodeThumbnail } from "./thumbnails";
import { ZipBuilder, ZipTooLarge, zipFits } from "./zipArchive";

export type NetworkDrive = { id: string; name: string; host: string; share: string; added_at: number };
export const networkMediaSource = () => window.MediaSource ?? (window as Window & { ManagedMediaSource?: typeof MediaSource }).ManagedMediaSource;
export const canStreamNetworkMedia = (name: string) => /\.(mp4|m4v|mov|m4a)$/i.test(name) && !!networkMediaSource();

export type NetworkEntry = FileDates & { name: string; path: string; folder: boolean; size: number; version: string };

// The node's version is size:modification-time-in-nanoseconds.
export function modifiedAt(entry: NetworkEntry): number { return Number(entry.version.split(":")[1] ?? 0) / 1e6; }
export function originalDate(entry: NetworkEntry): number { return listedOriginalDate(entry) || modifiedAt(entry); }

// How much one read may carry, as the node announces it (max_read in its list and browse replies).
// Every request passes through the node's interpreter one at a time, so fewer, larger reads are what
// makes a file fast. Until the node has said, reads keep to 512 KiB.
let maxRead = 524288;
function learn(reply: { max_read?: number }) { if (Number(reply.max_read) >= 65536) maxRead = Math.min(Number(reply.max_read), 16 * 1024 * 1024); }

let importSupported=false;
export const canImportNetworkFiles=()=>importSupported;
let importFoldersSupported=false;
export const canImportNetworkFolders=()=>importFoldersSupported;
let liveShares = false;
export const canShareNetworkFiles = () => liveShares;
let nodeStreams = false;

export async function listNetworkDrives(): Promise<NetworkDrive[]> {
  const result = await householdCall<{ drives?: NetworkDrive[]; max_read?: number; live_shares?: boolean; downloads?: boolean; import_to_files?: boolean; import_folder?: boolean }>("network.list");
  learn(result);importSupported=result.import_to_files===true;importFoldersSupported=result.import_folder===true;liveShares=result.live_shares===true;nodeStreams=result.downloads===true;
  if (!Array.isArray(result.drives)) throw new Error(t("The node refused this request."));
  return [...result.drives].sort((a, b) => (b.added_at - a.added_at) || a.name.localeCompare(b.name));
}

export async function browseNetwork(drive: NetworkDrive, path: string, includeHidden = false): Promise<NetworkEntry[]> {
  const result = await householdCall<{ entries?: NetworkEntry[]; max_read?: number }>("network.browse", { id: drive.id, path });
  learn(result);
  if (!Array.isArray(result.entries)) throw new Error(t("Cannot list this folder."));
  return result.entries.filter(entry => entry.name !== "." && entry.name !== ".." && (includeHidden || !entry.name.startsWith("."))).map(entry => ({ ...entry, size: Number(entry.size) || 0 }));
}

// The node's thumbnail for a photo or video: the page's covers ask together, in
// display order. `pageID` names the page being shown, so the node drops the
// previous page's unfinished covers when this one replaces it.
export function networkThumbnail(drive: NetworkDrive, entry: NetworkEntry, pageID = ""): Promise<NodeThumbnail> {
  const items = (list: { path: string; contentID: string }[]) => JSON.stringify(list.map(item => ({ path: item.path, content_id: item.contentID, version: item.contentID })));
  const values = (list: { path: string; contentID: string }[]) => pageID
    ? { id: drive.id, items: items(list), page_id: pageID }
    : { id: drive.id, items: items(list) };
  return requestThumbnail(`network:${drive.id}`, { path: entry.path, contentID: entry.version },
    async list => (await householdCall<{ thumbnails?: never[] }>("network.previews", values(list))).thumbnails ?? [],
    async item => {
      const row = await householdCall<Record<string, never>>("network.preview", { id: drive.id, path: item.path, version: item.contentID });
      return parseNodeThumbnail(row);
    });
}

// Start the covers of the page after the one on screen, once, without waiting:
// the node queues them behind this page's covers, so they are made by the time
// the reader turns the page. The answer is ignored; the page's own ask serves
// whatever is finished.
export async function warmNetworkPage(drive: NetworkDrive, entries: NetworkEntry[]) {
  const items = entries.filter(entry => !entry.folder && entry.size > 0).slice(0, 100);
  if (items.length === 0) return;
  try {
    await householdCall("network.previews", { id: drive.id, warm: "1",
      items: JSON.stringify(items.map(entry => ({ path: entry.path, content_id: entry.version, version: entry.version }))) });
  } catch { /* warming is opportunistic */ }
}

// Requests are served one at a time by the node, so more than two in flight only queues.
const IN_FLIGHT = 2;
function bytes(data: string) { const binary = atob(data); const out = new Uint8Array(binary.length); for (let i = 0; i < binary.length; i++) out[i] = binary.charCodeAt(i); return out; }

// Both downloads and media playback use the same authenticated, version-pinned reads.
export async function readNetworkRange(drive: NetworkDrive, entry: NetworkEntry, offset: number, count: number, signal?: AbortSignal): Promise<Uint8Array<ArrayBuffer>> {
  signal?.throwIfAborted();
  const length = Math.min(count, maxRead, entry.size - offset);
  if (!Number.isSafeInteger(offset) || offset < 0 || !Number.isSafeInteger(length) || length <= 0) throw new Error(t("Cannot open this file or folder on the share."));
  const reply = await householdCall<{ data?: string; size?: number }>("network.read", { id: drive.id, path: entry.path, version: entry.version, offset: String(offset), count: String(length) }, undefined, false, signal);
  signal?.throwIfAborted();
  const part = reply.data ? bytes(reply.data) : new Uint8Array();
  if (Number(reply.size) !== entry.size || part.length !== length) throw new Error(t("The file changed. Refresh the folder and download again."));
  return part;
}

// Where a network file's bytes come from. The owner's drive view reads through the
// signed household API (driveSource); a public share reads through its token
// (liveNetworkShares.ts). Either way each range is its own short node call, so a
// download never holds the node's LifeDrive application for longer than one read.
export type NetworkSource = {
  browse(path: string, signal?: AbortSignal): Promise<NetworkEntry[]>;
  read(entry: NetworkEntry, offset: number, count: number, signal?: AbortSignal): Promise<Uint8Array<ArrayBuffer>>;
  chunk(): number;
};
export function driveSource(drive: NetworkDrive): NetworkSource {
  return { browse: path => browseNetwork(drive, path, true), read: (entry, offset, count, signal) => readNetworkRange(drive, entry, offset, count, signal), chunk: () => maxRead };
}

// The whole file, in as few reads as the source allows (a 7 MB photo is one). Each range names the file's version,
// so a file that changes meanwhile fails rather than mixing two versions.
export async function readNetworkFile(source: NetworkSource, entry: NetworkEntry, progress: (done: number, total: number) => void, signal?: AbortSignal): Promise<Blob> {
  const total = entry.size, CHUNK = Math.max(1, Math.min(source.chunk(), total)), count = Math.ceil(total / CHUNK), parts: Uint8Array[] = new Array(count);
  let next = 0, done = 0;
  async function worker() {
    while (next < count) {
      signal?.throwIfAborted();
      const index = next++, offset = index * CHUNK, length = Math.min(CHUNK, total - offset);
      const part = await source.read(entry, offset, length, signal);
      parts[index] = part; done += part.length; progress(done, total);
    }
  }
  progress(0, total);
  await Promise.all(Array.from({ length: Math.min(IN_FLIGHT, count) }, worker));
  return new Blob(parts as BlobPart[]);
}

function saveBlob(blob: Blob, name: string) {
  const url = URL.createObjectURL(blob), link = document.createElement("a"); link.href = url; link.download = name; link.style.display = "none"; document.body.append(link); link.click(); link.remove(); setTimeout(() => URL.revokeObjectURL(url), 60000);
}

// The Transfers page lists each download with its progress (App.vue).
export type DownloadRow = { progress: (done: number, total: number) => void; end: (status: "complete" | "failed" | "cancelled") => void };
export type TrackDownload = (download: { name: string; size: number; folder: boolean; id?: string; cancel?: () => void }) => DownloadRow;

// The address of a file, or of a folder's ZIP64, that the node streams from its HTTPS download
// port straight to the browser, as Files and share links do. Null on a node without that port
// (or too old to offer it here); the caller then uses downloadNetworkEntry.
export async function networkStreamUrl(drive: NetworkDrive, entry: NetworkEntry, signal: AbortSignal): Promise<{ url: string; name: string; id?: string } | null> {
  const origin = nodeStreams ? await nodeHTTPSDownloadOrigin(signal) : "";
  if (!origin) return null;
  const reply = await householdCall<{ ticket: string; name: string; id?: string }>("network.download", { id: drive.id, path: entry.path, version: entry.version }, undefined, false, signal);
  return { url: relayDownloadUrl(origin, reply.ticket), name: reply.name, id: reply.id };
}

// Saves a file, or a folder as a stored ZIP (zipArchive.ts), assembled in the browser from
// bounded reads. Used by the owner's drive view and by public network shares alike.
export async function downloadNetworkEntry(source: NetworkSource, entry: NetworkEntry, status: (message: string) => void, signal: AbortSignal, progress: (done: number, total: number) => void = () => {}): Promise<void> {
  if (!entry.folder) {
    saveBlob(await readNetworkFile(source, entry, (done, total) => { progress(done, total); status(t("Downloading {0} · {1}%", entry.name, Math.round(done / Math.max(1, total) * 100))); }, signal), entry.name);
    return;
  }
  // List the whole tree first: a folder too large for one ZIP is refused
  // before any file is read, not after gigabytes have been.
  const items: { entry: NetworkEntry; path: string; size: number; directory: boolean }[] = [], visited = new Set<string>();
  async function list(folder: NetworkEntry, name: string): Promise<void> {
    if (visited.has(folder.path)) throw new Error(t("Cannot list this folder."));
    visited.add(folder.path); items.push({ entry: folder, path: name, size: 0, directory: true });
    for (const child of await source.browse(folder.path, signal)) {
      signal.throwIfAborted();
      if (!child.path.startsWith(folder.path.replace(/\/$/, "") + "/")) throw new Error(t("Cannot list this folder."));
      if (child.folder) await list(child, `${name}/${child.name}`);
      else items.push({ entry: child, path: `${name}/${child.name}`, size: child.size, directory: false });
    }
  }
  status(t("Preparing file…"));
  await list(entry, entry.name);
  if (!zipFits(items)) throw new ZipTooLarge();
  const zip = new ZipBuilder(), total = items.reduce((sum, item) => sum + item.size, 0);
  let finished = 0;
  for (const item of items) {
    signal.throwIfAborted();
    if (item.directory) { zip.addDirectory(item.path, modifiedAt(item.entry) || Date.now()); continue; }
    status(t("Preparing {0}…", item.entry.name));
    await zip.addFile(item.path, await readNetworkFile(source, item.entry, done => progress(finished + done, total), signal), modifiedAt(item.entry) || Date.now());
    finished += item.size;
  }
  saveBlob(zip.finish(), `${entry.name}.zip`);
}

const MIME: Record<string, string> = { "arw": "image/x-sony-arw", "sr2": "image/x-sony-sr2", "srf": "image/x-sony-srf", "dng": "image/x-adobe-dng", "cr2": "image/x-canon-cr2", "cr3": "image/x-canon-cr3", "crw": "image/x-canon-crw", "nef": "image/x-nikon-nef", "nrw": "image/x-nikon-nrw", "raf": "image/x-fuji-raf", "orf": "image/x-olympus-orf", "rw2": "image/x-panasonic-rw2", "pef": "image/x-pentax-pef", "srw": "image/x-samsung-srw", "raw": "image/x-panasonic-raw", "rwl": "image/x-leica-rwl", "3fr": "image/x-hasselblad-3fr", "fff": "image/x-hasselblad-fff", "iiq": "image/x-phaseone-iiq", "x3f": "image/x-sigma-x3f", "mos": "image/x-leaf-mos", "kdc": "image/x-kodak-kdc", "dcr": "image/x-kodak-dcr",  jpg: "image/jpeg", jpeg: "image/jpeg", png: "image/png", gif: "image/gif", webp: "image/webp", bmp: "image/bmp", avif: "image/avif", svg: "image/svg+xml",
  flv: "video/x-flv", avi: "video/x-msvideo", mp4: "video/mp4", m4v: "video/mp4", mov: "video/quicktime", webm: "video/webm", mkv: "video/x-matroska", mp3: "audio/mpeg", m4a: "audio/mp4", aac: "audio/aac", wav: "audio/wav", ogg: "audio/ogg", flac: "audio/flac", opus: "audio/ogg", pdf: "application/pdf" };
export const networkFileMime = (name: string) => MIME[name.toLowerCase().split(".").pop() ?? ""] ?? "application/octet-stream";

// The browser orchestrates bounded requests, never carries the file bytes.
// Completion requires the node's IPFS import and private catalog CID attachment.
export async function importNetworkFile(drive:NetworkDrive,entry:NetworkEntry,parent:string,name:string,progress:()=>void):Promise<void>{
  if(!canImportNetworkFiles())throw new Error(t("Upgrade this node before copying files from a network drive."));
  const scope=householdScope(),generation=householdGeneration();
  const current=()=>{progress();if(householdScope()!==scope||householdGeneration()!==generation)throw new Error(t("The drive changed. Refresh it before retrying; local files are preserved."))};
  current();
  type ImportReply={upload_id:string;next_offset?:number;storage_state?:string;object?:{content_id?:string}};
  const begun=await householdCall<ImportReply>("network.import",{id:drive.id,path:entry.path,version:entry.version,size:String(entry.size),destination_parent:parent,name});
  if(!begun.upload_id)throw new Error(t("The node refused this request."));
  try{
    while(true){
      current();
      const result=await householdCall<ImportReply>("network.import_step",{upload_id:begun.upload_id});
      current();
      if(result.storage_state==="committed"&&result.object?.content_id)return;
      if(result.storage_state!=="receiving")await new Promise(resolve=>setTimeout(resolve,1000));
    }
  }catch(error){
    // Never discard an accepted original; upload_abort retains those for the
    // durable catalog worker. Revoke/reset also stops the next bounded read.
    if(householdScope()===scope&&householdGeneration()===generation)await householdCall("upload_abort",{upload_id:begun.upload_id}).catch(()=>{});
    throw error;
  }
}

// A node that runs the copy itself takes one command; the files appear in the
// destination folder whether or not this page stays open. Watching is optional
// and merely reports what the node reports.
export async function importNetworkFolder(drive:NetworkDrive,entry:NetworkEntry,parent:string,name:string,current:()=>void):Promise<void>{
  if(!canImportNetworkFolders())throw new Error(t("Upgrade this node before copying files from a network drive."));
  type JobReply={job_id?:string;state?:string;error?:string;current?:string;bytes_done?:number;bytes_total?:number};
  const begun=await householdCall<JobReply>("network.import_folder",{id:drive.id,path:entry.path,destination_parent:parent,name});
  if(!begun.job_id)throw new Error(t("The node refused this request."));
  while(true){
    current();
    const status=await householdCall<JobReply>("network.import_status",{id:begun.job_id}).catch(()=>null);
    if(status){
      if(status.state==="complete")return;
      if(status.state==="failed")throw new Error(status.error||t("The request could not be completed."));
    }
    await new Promise(resolve=>setTimeout(resolve,3000));
  }
}
