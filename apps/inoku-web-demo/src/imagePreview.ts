// Decode serially so folder covers and fullscreen preloads do not allocate
// multiple RAW/HEIF decoder heaps at once.
let decoding: Promise<unknown> = Promise.resolve();

const rawExtension = /\.(arw|sr2|srf|dng|cr2|cr3|crw|nef|nrw|raf|orf|rw2|pef|srw|raw|rwl|3fr|fff|iiq|x3f|mos|kdc|dcr)$/i;

export function needsImageConversion(name: string, mediaType = "") {
  return rawExtension.test(name) || /\.(heic|heif)$/i.test(name) || /^image\/hei[cf](?:-sequence)?$/i.test(mediaType);
}

export async function browserImageBlob(blob: Blob, name: string): Promise<Blob> {
  if (!needsImageConversion(name, blob.type)) return blob;
  const result = decoding.catch(() => {}).then(async () => {
    if (rawExtension.test(name)) return rawImageBlob(blob);
    const { heicTo } = await import("heic-to/csp");
    return heicTo({ blob, type: "image/jpeg", quality: 0.9 });
  });
  decoding = result.then(() => {}, () => {});
  return result;
}

async function rawImageBlob(blob: Blob): Promise<Blob> {
  if (blob.size > 128 * 1024 * 1024) throw new Error("This image is too large to preview.");
  const buffer = await blob.arrayBuffer();
  return new Promise((resolve, reject) => {
    const worker = new Worker(new URL("./rawImage.worker.ts", import.meta.url), { type: "module" });
    const finish = (error?: Error, result?: Blob) => {
      clearTimeout(timeout); worker.terminate();
      if (error) reject(error); else resolve(result!);
    };
    const timeout = setTimeout(() => finish(new Error("RAW preview timed out.")), 90000);
    worker.onmessage = ({ data }: MessageEvent<{ blob?: Blob; error?: string }>) => {
      if (data.blob instanceof Blob) finish(undefined, data.blob);
      else finish(new Error(data.error || "RAW preview unavailable."));
    };
    worker.onerror = () => finish(new Error("RAW preview unavailable."));
    worker.onmessageerror = () => finish(new Error("RAW preview unavailable."));
    worker.postMessage(buffer, [buffer]);
  });
}
