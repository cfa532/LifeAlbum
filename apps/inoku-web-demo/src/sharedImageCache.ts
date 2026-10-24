import { onBeforeUnmount, ref } from "vue";
import { browserImageBlob } from "./imagePreview";

// Each share owns its cache and cancellation. Thumbnail reads are serialized;
// opening a photo moves it ahead of thumbnails that have not started yet.
export function useSharedImages<E extends { name: string; path: string }>(read: (entry: E, signal: AbortSignal) => Promise<Blob>) {
  const urls = ref<Record<string, string>>({});
  const controller = new AbortController();
  const held = new Map<string, { url: string; size: number }>();
  type Job = { entry: E; resolve: (url: string) => void; reject: (error: unknown) => void; promise: Promise<string>; foreground: boolean; detach?: () => void };
  const pending = new Map<string, Job>(), queue: Job[] = [];
  let active = false, bytes = 0, pinned = "";
  const key = (entry: E) => JSON.stringify([entry.path, (entry as E & { version?: string }).version ?? ""]);
  async function pump() {
    if (active || controller.signal.aborted) return;
    const job = queue.shift();
    if (!job) return;
    active = true;
    try {
      const original = await read(job.entry, controller.signal);
      controller.signal.throwIfAborted();
      const display = await browserImageBlob(original, job.entry.name);
      controller.signal.throwIfAborted();
      const id = key(job.entry), url = URL.createObjectURL(display);
      held.set(id, { url, size: display.size }); bytes += display.size;
      const next = { ...urls.value, [id]: url };
      for (const [old, value] of held) {
        if (bytes <= 192 * 1024 * 1024 && held.size <= 64) break;
        if (old === pinned || old === id) continue;
        URL.revokeObjectURL(value.url); bytes -= value.size; held.delete(old); delete next[old];
      }
      urls.value = next;
      job.resolve(url);
    } catch (error) { job.reject(error); }
    finally { job.detach?.(); pending.delete(key(job.entry)); active = false; void pump(); }
  }
  function get(entry: E, priority = false, signal?: AbortSignal): Promise<string> {
    if (signal?.aborted || controller.signal.aborted) return Promise.reject(new DOMException("Preview cancelled", "AbortError"));
    const id = key(entry), existing = held.get(id);
    if (priority) pinned = id;
    if (existing) { held.delete(id); held.set(id, existing); return Promise.resolve(existing.url); }
    let job = pending.get(id);
    if (!job) {
      let resolve!: Job["resolve"], reject!: Job["reject"];
      const promise = new Promise<string>((yes, no) => { resolve = yes; reject = no; });
      job = { entry, resolve, reject, promise, foreground: priority }; pending.set(id, job); queue.push(job);
      if (signal) {
        const queued = job;
        const cancel = () => {
          if (queued.foreground) return;
          const index = queue.indexOf(queued);
          if (index < 0) return; // At most one already-started thumbnail finishes.
          queue.splice(index, 1); pending.delete(id); queued.detach?.();
          queued.reject(new DOMException("Thumbnail left the page", "AbortError"));
        };
        signal.addEventListener("abort", cancel, { once: true });
        job.detach = () => signal.removeEventListener("abort", cancel);
      }
    }
    if (priority) {
      job.foreground = true;
      const index = queue.indexOf(job);
      if (index >= 0) { queue.splice(index, 1); queue.unshift(job); }
    }
    void pump(); return job.promise;
  }
  onBeforeUnmount(() => {
    controller.abort();
    for (const job of queue.splice(0)) job.reject(new DOMException("Share closed", "AbortError"));
    held.forEach(value => URL.revokeObjectURL(value.url)); held.clear(); urls.value = {};
  });
  return { urls, key, get };
}
