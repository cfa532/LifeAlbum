// A running clock and per-step breakdown for opening a share link.
//
// Opening a link waits on several things in turn -- the page and bundle
// loading, the sender's node being found, then share_open answering -- and the
// visitor sees one unexplained wait. This shows which of them it was. The clock
// counts from the start of the page's navigation (performance.now), so a slow
// bundle download appears as the first line rather than as nothing at all.
//
// It lives in the document body, outside Vue, because the wait spans main.ts
// (before Vue mounts) and App.vue (after). Every function is a no-op until
// startOpenTrace runs, which only a share link does, and again after
// hideOpenTrace.
let box: HTMLElement | null = null;
let ticker = 0;
let finished = false;
const lines: string[] = [];

const seconds = (ms: number) => `${(ms / 1000).toFixed(1)} s`;

function render() {
  if (!box) return;
  box.textContent = [`${seconds(performance.now())}${finished ? " total" : ""}`, ...lines].join("\n");
}

export function startOpenTrace() {
  if (box) return;
  box = document.createElement("div");
  box.setAttribute("role", "status");
  box.style.cssText = "position:fixed;left:12px;bottom:12px;z-index:2147483647;max-width:calc(100vw - 24px);" +
    "padding:6px 10px;border-radius:8px;background:rgba(32,48,43,.82);color:#fff;" +
    "font:12px/1.5 ui-monospace,Menlo,Consolas,monospace;white-space:pre-wrap;overflow-wrap:anywhere;pointer-events:none";
  document.body.appendChild(box);
  lines.push(`page load ${seconds(performance.now())}`);
  ticker = window.setInterval(render, 100);
  render();
}

// `startedAt` is a performance.now() reading taken when the step began.
export function traceStep(label: string, startedAt: number) {
  if (!box) return;
  lines.push(`${label} ${seconds(performance.now() - startedAt)}`);
  render();
}

// Removes the readout. A lookup that found a healthy address needs no
// explanation, so the page drops it then and keeps it only when something is
// wrong. Later steps are then ignored, like any call before startOpenTrace.
export function hideOpenTrace() {
  if (!box) return;
  window.clearInterval(ticker);
  box.remove();
  box = null;
}

// Stops the clock once the page has nothing left to wait for -- an answer, a
// refusal, or a password prompt. Steps that follow (the password retry) still
// list underneath.
export function finishOpenTrace() {
  if (!box || finished) return;
  finished = true;
  window.clearInterval(ticker);
  render();
}
