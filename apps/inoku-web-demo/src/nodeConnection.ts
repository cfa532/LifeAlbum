import { readonly, ref } from "vue";

const state = ref<"checking" | "online" | "offline">("checking");
export const nodeConnection = readonly(state);
const interval = 5 * 60 * 1000;
let scope = "", generation = 0, replies = 0, nextCheck = 0;
let probe: (() => Promise<void>) | undefined;
let pending: Promise<void> | undefined;
let timer: ReturnType<typeof setTimeout> | undefined;
const pause = (ms: number) => new Promise<void>(resolve => setTimeout(resolve, ms));
export class NodeTransportError extends Error {}

function schedule() {
  clearTimeout(timer);
  if (scope && state.value === "offline" && document.visibilityState === "visible") {
    timer = setTimeout(() => void checkNode(), Math.max(0, nextCheck - Date.now()));
  }
}
export function nodeResponded(expected = scope) {
  if (!scope || expected !== scope) return;
  replies++;
  const recovered = state.value === "offline";
  state.value = "online";
  clearTimeout(timer);
  if (recovered) dispatchEvent(new Event("lifedrive-node-recovered"));
}
export function configureNodeConnection(key: string, check: () => Promise<void>) {
  if (scope === key) return;
  stopNodeConnection();
  scope = key; probe = check;
  void checkNode();
}
export function stopNodeConnection() {
  generation++; scope = ""; probe = undefined; pending = undefined;
  clearTimeout(timer); state.value = "checking";
}
export function checkNode(attempts = 2): Promise<void> {
  if (pending) return pending;
  if (!scope || !probe) return Promise.resolve();
  const run = generation, before = replies, expected = scope, check = probe;
  pending = (async () => {
    for (let attempt = 0; attempt < attempts; attempt++) {
      if (attempt) await pause(2000);
      if (run !== generation) return;
      try { await check(); if (run === generation) nodeResponded(expected); return; }
      catch { /* Only this harmless probe is repeated, never a write. */ }
    }
    if (run === generation && before === replies) state.value = "offline";
  })().finally(() => {
    if (run !== generation) return;
    pending = undefined; nextCheck = Date.now() + interval; schedule();
  });
  return pending;
}
// A backend action tries immediately even while offline. Read-only operations
// may be replayed; a write's lost response is checked with a harmless probe.
export async function nodeRequest<T>(readOnly: boolean, action: () => Promise<T>): Promise<T> {
  const run = generation, before = replies;
  try { return await action(); }
  catch (error) {
    if (!(error instanceof NodeTransportError) || run !== generation) throw error;
    if (readOnly) {
      await pause(2000);
      if (run !== generation) throw error;
      try { return await action(); }
      catch (retryError) { if (!(retryError instanceof NodeTransportError)) throw retryError; }
    }
    if (run === generation && before === replies) await checkNode(1);
    throw error;
  }
}
document.addEventListener("visibilitychange", schedule);
