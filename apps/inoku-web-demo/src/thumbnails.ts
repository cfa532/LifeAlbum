// The node's thumbnail answer, one shape for personal files and shared drives. Every request
// passes through the node's interpreter one at a time, so covers asked for within a few
// milliseconds travel together as one request, for one drive, in the order asked — a whole
// paged screen at once, so the node generates exactly the page in the order shown.
export type NodeThumbnail = { status: "ready"; url: string } | { status: "pending"; retryAfter: number } | { status: "unavailable" };
export type ThumbnailItem = { path: string; contentID: string };
type Row = { path?: string; status?: string; retry_after?: number | string; bytes?: string; media_type?: string; content_id?: string };

export function parseNodeThumbnail(row: Row | undefined): NodeThumbnail {
  // The node paces cover completion, so a pending re-ask after one second
  // renders each cover as it finishes instead of in clumps.
  if (row?.status === "pending") return { status: "pending", retryAfter: Math.min(300, Math.max(1, Number(row.retry_after) || 1)) };
  // The node sends the JPEG as base64; a data URL shows it with no further request.
  if (row?.status === "ready" && row.bytes) return { status: "ready", url: `data:${row.media_type || "image/jpeg"};base64,${row.bytes}` };
  return { status: "unavailable" };
}

type Waiting = { item: ThumbnailItem; resolve: (value: NodeThumbnail) => void; reject: (reason: unknown) => void };
type Group = { waiting: Waiting[]; send: (items: ThumbnailItem[]) => Promise<Row[]>; single: (item: ThumbnailItem) => Promise<NodeThumbnail> };
// One page asks as one request; the node's own bound (128) is the ceiling.
const MAXIMUM = 128;
const open = new Map<string, Group>();
let legacy = false;

async function transmit(group: Group) {
  const waiting = group.waiting;
  try {
    const rows = await group.send(waiting.map(entry => entry.item));
    waiting.forEach((entry, index) => entry.resolve(rows[index]?.path === entry.item.path ? parseNodeThumbnail(rows[index]) : { status: "unavailable" }));
  } catch (error) {
    if (String((error as Error)?.message ?? error).includes("is not available in household mode")) {
      // A node without batching: ask for each file on its own.
      legacy = true;
      waiting.forEach(entry => group.single(entry.item).then(entry.resolve, entry.reject));
    } else waiting.forEach(entry => entry.reject(error));
  }
}

export function requestThumbnail(name: string, item: ThumbnailItem, send: Group["send"], single: Group["single"]): Promise<NodeThumbnail> {
  if (legacy) return single(item);
  return new Promise((resolve, reject) => {
    let group = open.get(name);
    if (!group) {
      const created: Group = { waiting: [], send, single };
      group = created;
      open.set(name, created);
      setTimeout(() => { if (open.get(name) === created) { open.delete(name); void transmit(created); } }, 40);
    }
    group.waiting.push({ item, resolve, reject });
    // A full batch goes now; a request after it starts the next one.
    if (group.waiting.length >= MAXIMUM) { open.delete(name); void transmit(group); }
  });
}

// Asks the node for covers until each is ready or refused, while the page that wanted
// them is shown, as the phones do. A cover the node is making comes in time; the node
// makes them about one a second and works only on covers still being asked for. A failed
// request says nothing about the files in it, and one failed request can hold a whole
// batch, so they are asked again later rather than left as icons until the folder is
// reopened. A hidden tab asks nothing: nobody is waiting, and the node would stop
// counting these covers as on screen anyway.
export async function awaitCovers<T>(items: T[], ask: (item: T) => Promise<NodeThumbnail>,
  ready: (item: T, url: string) => void, current: () => boolean): Promise<void> {
  const pause = (seconds: number) => new Promise(resolve => window.setTimeout(resolve, seconds * 1000));
  let waiting = items;
  while (waiting.length && current()) {
    if (document.hidden) { await pause(3); continue; }
    const still: T[] = []; let delay = 3;
    await Promise.all(waiting.map(async item => {
      try {
        const cover = await ask(item);
        if (!current()) return;
        if (cover.status === "ready") ready(item, cover.url);
        else if (cover.status === "pending") { still.push(item); delay = Math.max(delay, cover.retryAfter); }
      } catch { still.push(item); delay = 30; }
    }));
    waiting = still;
    if (waiting.length && current()) await pause(Math.min(30, delay));
  }
}
