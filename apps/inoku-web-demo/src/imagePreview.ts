// Load the HEIF decoder only for Apple photo previews. Decode serially to avoid
// allocating multiple full-resolution decoder heaps for a folder of photos.
let decoding: Promise<unknown> = Promise.resolve();

export function needsImageConversion(name: string, mediaType = "") {
  return /\.(heic|heif)$/i.test(name) || /^image\/hei[cf](?:-sequence)?$/i.test(mediaType);
}

export async function browserImageBlob(blob: Blob, name: string): Promise<Blob> {
  if (!needsImageConversion(name, blob.type)) return blob;
  const result = decoding.catch(() => {}).then(async () => {
    const { heicTo } = await import("heic-to/csp");
    return heicTo({ blob, type: "image/jpeg", quality: 0.9 });
  });
  decoding = result.then(() => {}, () => {});
  return result;
}
