// Leither admits one invocation per application. Keep unopened covers behind
// foreground file reads rather than filling that slot with background work.
export function nodeCallPriority(operation: string): number {
  if (["network.read", "file_read", "file.ticket", "file_ticket", "drive_download", "network.download", "read", "download", "stat"].includes(operation)) return 1;
  if (["network.preview", "network.previews", "video_poster", "thumbnails", "preview", "previews"].includes(operation)) return -1;
  return 0;
}

type Waiting = { priority: number; start: () => void };
type Queue = { active: boolean; waiting: Waiting[] };
const queues = new Map<string, Queue>();

export async function withNodeCall<T>(key: string, priority: number, signal: AbortSignal | undefined, work: () => Promise<T>): Promise<T> {
  signal?.throwIfAborted();
  let queue = queues.get(key);
  if (!queue) { queue = { active: false, waiting: [] }; queues.set(key, queue); }
  const held = queue;
  await new Promise<void>((resolve, reject) => {
    if (!held.active) { held.active = true; resolve(); return; }
    const waiting: Waiting = { priority, start: () => { signal?.removeEventListener("abort", cancel); resolve(); } };
    const cancel = () => {
      const index = held.waiting.indexOf(waiting);
      if (index >= 0) { held.waiting.splice(index, 1); reject(signal?.reason); }
    };
    held.waiting.push(waiting);
    signal?.addEventListener("abort", cancel, { once: true });
  });
  try { signal?.throwIfAborted(); return await work(); }
  finally {
    if (held.waiting.length) {
      // The first request at the highest priority wins; ties preserve order.
      const priority = Math.max(...held.waiting.map(entry => entry.priority));
      held.waiting.splice(held.waiting.findIndex(entry => entry.priority === priority), 1)[0].start();
    } else { held.active = false; queues.delete(key); }
  }
}
