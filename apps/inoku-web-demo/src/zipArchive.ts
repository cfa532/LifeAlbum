// Builds a ZIP archive in the browser. Files are stored, not compressed: the
// photos, videos and documents LifeDrive holds are already compressed, and
// storing keeps the CRC the only pass over the bytes.
//
// This writes the classic ZIP format, with no ZIP64 records. An archive past
// its limits (about 4 GiB, or 65,535 entries) fails with ZipTooLarge instead of
// producing a file other tools cannot open.

export class ZipTooLarge extends Error {
  constructor() { super("The archive is larger than a ZIP file can hold."); }
}

const MAX_ENTRIES = 0xffff;
const MAX_BYTES = 0xffffffff;
const CHUNK = 8 * 1024 * 1024;
// General-purpose flag bit 11: names are UTF-8.
const UTF8_NAMES = 0x0800;
const DOS_DIRECTORY = 0x10;
const DOS_EPOCH = Date.UTC(1980, 0, 1);

let crcTable: Uint32Array | null = null;
function table() {
  if (crcTable) return crcTable;
  crcTable = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    crcTable[n] = c >>> 0;
  }
  return crcTable;
}

async function crc32(blob: Blob) {
  const t = table();
  let crc = 0xffffffff;
  for (let offset = 0; offset < blob.size; offset += CHUNK) {
    const bytes = new Uint8Array(await blob.slice(offset, offset + CHUNK).arrayBuffer());
    for (let i = 0; i < bytes.length; i++) crc = t[(crc ^ bytes[i]) & 0xff] ^ (crc >>> 8);
  }
  return (crc ^ 0xffffffff) >>> 0;
}

// DOS time has two-second resolution and no zone, and starts in 1980.
function dosDateTime(ms: number) {
  const date = new Date(Math.min(Math.max(ms, DOS_EPOCH), Date.UTC(2107, 11, 31)));
  return {
    time: (date.getHours() << 11) | (date.getMinutes() << 5) | (date.getSeconds() >> 1),
    day: ((date.getFullYear() - 1980) << 9) | ((date.getMonth() + 1) << 5) | date.getDate(),
  };
}

// An extractor that treats a backslash as a separator, or follows "..", would
// write outside the folder the user chose, so no segment may do either.
function safeName(path: string, directory: boolean) {
  const segments = path.split("/").filter(segment => segment !== "").map(segment => {
    const clean = segment.replace(/[\\\u0000-\u001f]/g, "_");
    return clean === "." || clean === ".." ? `_${clean}` : clean;
  });
  return segments.join("/") + (directory ? "/" : "");
}

// Whether these files and folders fit in one archive, so a caller that knows
// the sizes from a listing can refuse before reading any bytes.
export function zipFits(items: { path: string; size: number; directory: boolean }[]) {
  if (items.length > MAX_ENTRIES) return false;
  let total = 22;
  for (const item of items) total += 76 + 2 * new TextEncoder().encode(safeName(item.path, item.directory)).length + (item.directory ? 0 : item.size);
  return total <= MAX_BYTES;
}

export class ZipBuilder {
  private parts: BlobPart[] = [];
  private central: Uint8Array<ArrayBuffer>[] = [];
  private offset = 0;

  // Add after every file's bytes are available: the CRC and size go in the
  // local header, so no data descriptor is needed.
  async addFile(path: string, blob: Blob, modifiedAt: number) {
    this.add(safeName(path, false), blob, await crc32(blob), modifiedAt, false);
  }

  addDirectory(path: string, modifiedAt: number) {
    this.add(safeName(path, true), null, 0, modifiedAt, true);
  }

  finish() {
    let centralSize = 0;
    for (const record of this.central) centralSize += record.length;
    if (this.offset + centralSize > MAX_BYTES) throw new ZipTooLarge();
    const end = new Uint8Array(new ArrayBuffer(22));
    const view = new DataView(end.buffer);
    view.setUint32(0, 0x06054b50, true);
    view.setUint16(8, this.central.length, true);
    view.setUint16(10, this.central.length, true);
    view.setUint32(12, centralSize, true);
    view.setUint32(16, this.offset, true);
    return new Blob([...this.parts, ...this.central, end], { type: "application/zip" });
  }

  private add(name: string, blob: Blob | null, crc: number, modifiedAt: number, directory: boolean) {
    if (!name) return;
    const size = blob?.size ?? 0;
    const encoded = new TextEncoder().encode(name);
    // Offsets are 32-bit, so the next entry must end inside the limit, headers included.
    if (this.central.length + 1 > MAX_ENTRIES || this.offset + 30 + encoded.length + size > MAX_BYTES) throw new ZipTooLarge();
    const { time, day } = dosDateTime(modifiedAt);

    const local = new Uint8Array(new ArrayBuffer(30 + encoded.length));
    const lv = new DataView(local.buffer);
    lv.setUint32(0, 0x04034b50, true);
    lv.setUint16(4, 20, true);
    lv.setUint16(6, UTF8_NAMES, true);
    lv.setUint16(10, time, true);
    lv.setUint16(12, day, true);
    lv.setUint32(14, crc, true);
    lv.setUint32(18, size, true);
    lv.setUint32(22, size, true);
    lv.setUint16(26, encoded.length, true);
    local.set(encoded, 30);

    const entry = new Uint8Array(new ArrayBuffer(46 + encoded.length));
    const cv = new DataView(entry.buffer);
    cv.setUint32(0, 0x02014b50, true);
    cv.setUint16(4, 20, true);
    cv.setUint16(6, 20, true);
    cv.setUint16(8, UTF8_NAMES, true);
    cv.setUint16(12, time, true);
    cv.setUint16(14, day, true);
    cv.setUint32(16, crc, true);
    cv.setUint32(20, size, true);
    cv.setUint32(24, size, true);
    cv.setUint16(28, encoded.length, true);
    cv.setUint32(38, directory ? DOS_DIRECTORY : 0, true);
    cv.setUint32(42, this.offset, true);
    entry.set(encoded, 46);

    this.parts.push(local);
    if (blob) this.parts.push(blob);
    this.central.push(entry);
    this.offset += local.length + size;
  }
}
