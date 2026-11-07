// A separate, bounded cache survives application releases without touching originals.
const STORE = "thumbnails";
async function database(): Promise<IDBDatabase> {
  return new Promise((resolve, reject) => {
    const request = indexedDB.open("lifedrive-thumbnails-v1", 1);
    request.onupgradeneeded = () => request.result.createObjectStore(STORE).createIndex("savedAt", "savedAt");
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error);
  });
}
export async function savedThumbnail(key: string): Promise<Blob | null> {
  try {
    const db = await database();
    try {
      return await new Promise((resolve, reject) => {
        const request = db.transaction(STORE).objectStore(STORE).get(key);
        request.onsuccess = () => resolve(request.result?.blob ?? null);
        request.onerror = () => reject(request.error);
      });
    } finally { db.close(); }
  } catch { return null; } // Storage restrictions must never prevent previews.
}
export async function keepThumbnail(key: string, url: string): Promise<Blob | null> {
  let thumbnail: Blob | null = null;
  try {
    const image = new Image();
    image.crossOrigin = "anonymous";
    await new Promise<void>((resolve, reject) => {
      image.onload = () => resolve(); image.onerror = reject; image.src = url;
    });
    const scale = Math.min(1, 480 / Math.max(image.naturalWidth, image.naturalHeight));
    const canvas = document.createElement("canvas");
    canvas.width = Math.max(1, Math.round(image.naturalWidth * scale));
    canvas.height = Math.max(1, Math.round(image.naturalHeight * scale));
    const context = canvas.getContext("2d");
    if (!context) return null;
    context.drawImage(image, 0, 0, canvas.width, canvas.height);
    const blob = await new Promise<Blob | null>(resolve => canvas.toBlob(resolve, "image/webp", 0.8));
    if (!blob || blob.size > 512 * 1024) return null;
    thumbnail = blob;
    const db = await database();
    try {
      await new Promise<void>((resolve, reject) => {
        const transaction = db.transaction(STORE, "readwrite"), store = transaction.objectStore(STORE);
        store.put({ blob, savedAt: Date.now() }, key);
        const count = store.count();
        count.onsuccess = () => {
          let excess = count.result - 512;
          if (excess <= 0) return;
          const cursor = store.index("savedAt").openCursor();
          cursor.onsuccess = () => { if (cursor.result && excess-- > 0) { cursor.result.delete(); cursor.result.continue(); } };
        };
        transaction.oncomplete = () => resolve();
        transaction.onabort = transaction.onerror = () => reject(transaction.error);
      });
    } finally { db.close(); }
  } catch { /* A full cache or an unsupported image leaves the live cover intact. */ }
  return thumbnail;
}
