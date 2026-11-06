export type DownloadProgress = (received: number, total: number) => void;

export async function imageDisplayUrl(blob: Blob, signal?: AbortSignal): Promise<string> {
  const url = URL.createObjectURL(blob), image = new Image();
  try {
    image.src = url;
    await image.decode();
    signal?.throwIfAborted();
    return url;
  } catch (error) { URL.revokeObjectURL(url); throw error; }
}

// Count received bytes, rather than estimating progress with a timer. The
// caller's catalog size takes precedence over a compressed Content-Length.
export async function mediaResponseBlob(response: Response, size = 0, progress?: DownloadProgress): Promise<Blob> {
  const total = size || Number(response.headers.get("content-length")) || 0;
  progress?.(0, total);
  if (!response.body || !progress) {
    const blob = await response.blob();
    progress?.(blob.size, total || blob.size);
    return blob;
  }
  const reader = response.body.getReader(), parts: Uint8Array<ArrayBuffer>[] = [];
  let received = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      parts.push(value); received += value.length; progress(received, total);
    }
  } finally { reader.releaseLock(); }
  progress(received, total || received);
  return new Blob(parts, { type: response.headers.get("content-type") || "" });
}
