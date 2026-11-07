import { onBeforeUnmount, ref } from "vue";
import { browserImageBlob } from "./imagePreview";
import { imageDisplayUrl, type DownloadProgress } from "./mediaDownload";

// Browsing requests derivatives only. Opening a photo uses a separate cache
// entry and may read its original; a small cover must not satisfy that request.
export function useSharedImages<E extends { name: string; path: string }>(
  read: (entry: E, signal: AbortSignal, progress: DownloadProgress) => Promise<Blob>,
  preview: (entry: E, signal: AbortSignal, yieldSignal?: AbortSignal) => Promise<Blob | null>,
) {
  const urls = ref<Record<string, string>>({});
  const downloads = ref<Record<string, number | null>>({});
  const controller = new AbortController();
  const held = new Map<string, { id: string; url: string; size: number }>();
  type Job = { entry: E; full: boolean; resolve: (url: string) => void; reject: (error: unknown) => void; promise: Promise<string>; work: AbortController; yield?: AbortController; detach?: () => void };
  const pending = new Map<string, Job>(), queue: Job[] = [];
  let active: Job | undefined, bytes = 0, pinned = "";
  const key = (entry: E) => JSON.stringify([entry.path, (entry as E & { version?: string }).version ?? ""]);
  const requestKey = (entry: E, full: boolean) => JSON.stringify([key(entry), full]);
  async function pump() {
    if (active || controller.signal.aborted) return;
    const job = queue.shift();
    if (!job) return;
    active = job;
    const signal = AbortSignal.any([controller.signal, job.work.signal]);
    job.yield = new AbortController();
    let yielded = false;
    try {
      let display: Blob | null;
      if (job.full) {
        const id = key(job.entry);
        downloads.value = { ...downloads.value, [id]: 0 };
        const original = await read(job.entry, signal, (received, total) => {
          downloads.value = { ...downloads.value, [id]: total > 0 ? Math.min(1, received / total) : null };
        });
        downloads.value = { ...downloads.value, [id]: 1 };
        signal.throwIfAborted();
        display = await browserImageBlob(original, job.entry.name);
      } else {
        display = await preview(job.entry, signal, job.yield.signal);
      }
      signal.throwIfAborted();
      if (!display) { job.resolve(""); return; }
      const id = key(job.entry), url = job.full ? await imageDisplayUrl(display, signal) : URL.createObjectURL(display), cacheKey = requestKey(job.entry, job.full);
      held.set(cacheKey, { id, url, size: display.size }); bytes += display.size;
      const next = { ...urls.value, [id]: held.get(requestKey(job.entry, true))?.url ?? url };
      for (const [old, value] of held) {
        if (bytes <= 192 * 1024 * 1024 && held.size <= 64) break;
        if (old === pinned || old === cacheKey) continue;
        URL.revokeObjectURL(value.url); bytes -= value.size; held.delete(old);
        if (next[value.id] === value.url) {
          const cover = held.get(JSON.stringify([value.id, false]));
          if (cover) next[value.id] = cover.url;
          else delete next[value.id];
        }
      }
      urls.value = next;
      job.resolve(url);
    } catch (error) {
      if (!job.full && job.yield.signal.aborted && !signal.aborted) {
        // Resume the thumbnail later without making its cell retry or losing its promise.
        yielded = true; queue.push(job);
      } else job.reject(error);
    }
    finally {
      if (!yielded) {
        if (job.full) delete downloads.value[key(job.entry)];
        job.detach?.(); pending.delete(requestKey(job.entry, job.full));
      }
      active = undefined; void pump();
    }
  }
  function get(entry: E, full = false, signal?: AbortSignal): Promise<string> {
    if (signal?.aborted || controller.signal.aborted) return Promise.reject(new DOMException("Preview cancelled", "AbortError"));
    const id = requestKey(entry, full);
    const originalKey = requestKey(entry, true);
    const cachedKey = !full && held.has(originalKey) ? originalKey : id;
    const existing = held.get(cachedKey);
    if (full) {
      pinned = id;
      for (const old of [...queue]) {
        if (!old.full || requestKey(old.entry, true) === id) continue;
        queue.splice(queue.indexOf(old), 1); old.work.abort(); old.detach?.();
        pending.delete(requestKey(old.entry, true)); delete downloads.value[key(old.entry)];
        old.reject(new DOMException("Another photo was opened", "AbortError"));
      }
      if (active?.full && requestKey(active.entry, true) !== id) active.work.abort();
    }
    if (existing) { held.delete(cachedKey); held.set(cachedKey, existing); return Promise.resolve(existing.url); }
    let job = pending.get(id);
    if (!job) {
      let resolve!: Job["resolve"], reject!: Job["reject"];
      const promise = new Promise<string>((yes, no) => { resolve = yes; reject = no; });
      job = { entry, full, resolve, reject, promise, work: new AbortController() }; pending.set(id, job); queue.push(job);
      if (full) downloads.value = { ...downloads.value, [key(entry)]: 0 };
      if (signal) {
        const queued = job;
        const cancel = () => {
          const index = queue.indexOf(queued);
          if (index < 0) { queued.work.abort(); return; }
          queue.splice(index, 1); pending.delete(id); queued.detach?.();
          queued.reject(new DOMException("Thumbnail left the page", "AbortError"));
        };
        signal.addEventListener("abort", cancel, { once: true });
        job.detach = () => signal.removeEventListener("abort", cancel);
      }
    }
    if (full) {
      const index = queue.indexOf(job);
      if (index >= 0) { queue.splice(index, 1); queue.unshift(job); }
      // The preview helper yields after its current RPC, or immediately during a retry delay.
      if (active && !active.full) active.yield?.abort();
    }
    void pump(); return job.promise;
  }
  onBeforeUnmount(() => {
    controller.abort();
    for (const job of queue.splice(0)) job.reject(new DOMException("Share closed", "AbortError"));
    held.forEach(value => URL.revokeObjectURL(value.url)); held.clear(); urls.value = {};
  });
  return { urls, downloads, key, get };
}
