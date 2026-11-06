import { runPublic, sharePasswordDigest, viewerToken } from "./leitherClient";
import { parseNodeThumbnail } from "./thumbnails";

// Share previews resolve the visitor's relative path on the node. Never use an
// owner's private file path or CID, even when its thumbnail is already cached.
export function sharedImagePreview(token: string, password: string) {
  const viewer = viewerToken(), password_hash = password ? sharePasswordDigest(token, password) : "";
  return async (entry: { name: string; path: string; version?: string }, signal: AbortSignal, yieldSignal?: AbortSignal): Promise<Blob | null> => {
    const waiting = yieldSignal ? AbortSignal.any([signal, yieldSignal]) : signal;
    const deadline = Date.now() + 90000;
    while (true) {
      waiting.throwIfAborted();
      let row: { status?: string; bytes?: string; media_type?: string; retry_after?: number };
      try {
        row = await runPublic("network_share", {
          op: "preview", token, viewer, password_hash, path: entry.path, version: entry.version ?? "",
        }, [], signal);
      } catch (error) {
        waiting.throwIfAborted();
        // Older nodes may have no preview operation. Leave the file icon in lists.
        // Explicit share failures still stop the read (expiry, revocation, etc.).
        const message = String((error as Error)?.message);
        if (["not_found", "expired", "exhausted", "password", "changed", "invalid_token"]
          .some(code => message.includes(`lifedrive.share.${code}`))) throw error;
        return null;
      }
      waiting.throwIfAborted();
      const answer = parseNodeThumbnail(row);
      if (answer.status === "ready") {
        const binary = atob(row.bytes!);
        return new Blob([Uint8Array.from(binary, char => char.charCodeAt(0))], { type: row.media_type || "image/jpeg" });
      }
      if (answer.status !== "pending" || Date.now() >= deadline) return null;
      // Snapshot generation runs asynchronously; pending is not a decode failure.
      await new Promise<void>((resolve, reject) => {
        const cancel = () => { clearTimeout(timer); reject(waiting.reason); };
        const timer = setTimeout(() => {
          waiting.removeEventListener("abort", cancel); resolve();
        }, Math.min(answer.retryAfter * 1000, deadline - Date.now()));
        waiting.addEventListener("abort", cancel, { once: true });
      });
    }
  };
}
