// The one published LifeDrive application, authored by the publisher key and
// synced by every node that runs it. A Leither bootstrap or an explicit ?aid=
// still wins, so a test build can be addressed directly, but the shared client
// needs no query string to know which application it is.
import { traceStep } from "./openTrace";
import { sharedDownloadHash, sharedDownloadHref, type SharedDownload } from "./sharedDownload";

const PUBLISHED_APP_ID = "FKI2uZtAp6ZjUeecxQ4PvBq4bvK";
const DEVELOPMENT_NODE = "http://192.168.99.1:8002";

type LeitherBootstrap = {
  aid?: unknown;
  mid?: unknown;
  ips?: unknown;
  CurNode?: unknown;
};

declare global {
  interface Window {
    getParam?: () => LeitherBootstrap;
  }
}

function text(value: unknown): string {
  return typeof value === "string" ? value.trim() : "";
}

function bootstrap(): LeitherBootstrap | null {
  try {
    return typeof window.getParam === "function" ? window.getParam() : null;
  } catch {
    return null;
  }
}

function normalizeNode(value: unknown): string {
  const address = text(value);
  if (!address) return "";
  const candidate = /^https?:\/\//i.test(address) ? address : `http://${address}`;
  try {
    return new URL(candidate).origin;
  } catch {
    return "";
  }
}

function appIdFromLocation(): string {
  const query = new URLSearchParams(window.location.search);
  const queryId = query.get("aid") || query.get("mid");
  if (queryId) return queryId;
  const match = window.location.pathname.match(/\/mm\/([^/:]+)(?::[^/]+)?\//);
  return match?.[1] || "";
}

// The page's own origin is preferred on HTTPS, and node addresses are used only
// when they can actually be reached from it. A Leither bootstrap advertises node
// addresses as bare host:port, which resolve to http://, and a browser blocks
// every one of those from an HTTPS page as mixed content -- so taking one would
// guarantee failure while the same origin already proxies to the node.
function servingNode(param: LeitherBootstrap | null): string {
  const secure = window.location.protocol === "https:";
  if (param && Array.isArray(param.ips)) {
    const index = typeof param.CurNode === "number" ? param.CurNode : 0;
    const candidates = [param.ips[index], ...param.ips];
    for (const address of candidates) {
      const candidate = normalizeNode(address);
      // On HTTPS an http:// node is unreachable, not merely second best.
      if (candidate && !(secure && candidate.startsWith("http://"))) return candidate;
    }
  }
  // The page's own origin, but only where the page could be a node.
  //
  // A client with no Leither bootstrap is served by a static host -- the shared
  // one at drive.lepan.org answers no RPC at all -- and taking its origin as the
  // node produced a sign-in code addressed to a web server: the phone had
  // nowhere to deposit a pass, and the browser waited for one that could never
  // arrive. Reached at an address rather than a name, the page really is the
  // node, which is how an owner opens their own drive from inside the house.
  //
  // No port test: a page served on 443 or 80 has an empty location.port, and
  // requiring one left the node address empty on exactly the public addresses
  // LifeDrive hands out.
  if (isNodeAddress(window.location.hostname) && /^https?:$/.test(window.location.protocol)) {
    return window.location.origin;
  }
  return "";
}

// Whether a host is an address rather than a name. A name is served by whatever
// machine happens to hold the client; an address is the node itself.
function isNodeAddress(host: string): boolean {
  return host === "localhost" || /^\d{1,3}(\.\d{1,3}){3}$/.test(host) ||
    host.endsWith(".local") || host === "[::1]" || host.startsWith("[");
}

const param = bootstrap();
const runtimeAppId = text(param?.aid) || text(param?.mid) || appIdFromLocation();
const runtimeNode = servingNode(param);

// A Leither domain bootstrap and the node's own /entry response both carry the
// application version. Honour it instead of always asking for "last" so a
// specific published version can be addressed.
const runtimeVersion = text((param as { ver?: unknown } | null)?.ver) ||
  new URLSearchParams(window.location.search).get("ver") || "";

export const LIFEDRIVE_APP_VERSION = runtimeVersion || "last";
export const LIFEDRIVE_APP_ID = runtimeAppId || PUBLISHED_APP_ID;
const BOOTSTRAP_NODE_URL = runtimeNode || (import.meta.env.DEV ? DEVELOPMENT_NODE : "");

// Where this browser's own node is.
//
// When the client is served by the household's node the answer is the page
// origin, and the bootstrap supplies it. When one published client serves every
// household -- the point of publishing the application once -- the page origin
// is the shared client, not anybody's data, so the node has to be addressed
// some other way.
//
// That way is the node's own id, carried by the identity file and routed by a
// gateway that resolves it through Leither. The gateway exists because a
// WebCrypto device key needs a secure origin while Leither advertises nodes as
// bare host:port, which a browser refuses to load from an HTTPS page. One
// gateway serves every household; nothing about it is per-household.
//
// This replaced <public_username>.lepan.org, which cost a DNS record and an
// nginx vhost per household and put a node's address in DNS. public_username is
// a display name again. See docs/LIFEDRIVE_NODE_ID_GATEWAY.md.
let resolvedNodeUrl = BOOTSTRAP_NODE_URL;
let resolvedNodeId = "";
// The node resolvedNodeUrl was found for; empty until a lookup has finished.
let foundNodeId = "";

// Where a household's node actually is.
//
// TweetWeb's way, and the phone's: ask a node that runs this application where
// the household node lives, check that one of its addresses answers *as* that
// node, and talk to it directly from then on. Nothing of a household's passes
// through anyone else's machine, and byte ranges survive, so video seeks.
//
// This replaced a gateway that resolved node ids and proxied every call. The
// gateway existed because a WebCrypto device key needs a secure origin, and an
// HTTPS page may not load `http://host:port` -- so one certificate had to stand
// in front of every household, and all their traffic went through it. Signing
// in by scanning removed the reason: the phone holds the key and the browser
// only carries a session, so the page can be plain HTTP and reach the node
// itself. See docs/LIFEDRIVE_QR_LOGIN.md.
//
// It rests on two things measured against live nodes: Leither answers
// `/entry?...&entry=<name>` as JSON over GET with `Access-Control-Allow-Origin:
// *`, and `node_ips` is a DHT lookup rather than a registry, so any node
// running this application can resolve any other.
//
// Which nodes to ask comes from the page itself: a Leither boot page carries
// window.setParam({ips, addrs, ...}) listing every node running the application,
// and drive.lepan.org is such a page. Nothing here names a node. entryNodes() is
// only an operator override for a page that has no such block.
function entryNodes(): string[] {
  return (localStorage.getItem("lifedrive.entry-nodes") || "")
    .split(",").map(one => one.trim()).filter(Boolean);
}

// The household this browser belongs to, without anybody typing it.
//
// A shared client cannot know whose drive it is: the sign-in code names where
// the pass will be deposited, and the phone deposits only at home, because the
// node requires the depositor to own the drive it is writing to. So the link
// handed out carries the id -- http://drive.lepan.org/?n=<node id> -- and the
// browser keeps it, so the bare address works from then on.
const REMEMBERED_HOUSEHOLD = "lifedrive.household";

export function linkedNodeId(): string {
  const asked = new URLSearchParams(window.location.search).get("n") ||
    new URLSearchParams(window.location.search).get("node") || "";
  if (isNodeId(asked)) {
    localStorage.setItem(REMEMBERED_HOUSEHOLD, asked);
    return asked;
  }
  const kept = localStorage.getItem(REMEMBERED_HOUSEHOLD) || "";
  return isNodeId(kept) ? kept : "";
}

export function forgetHousehold(): void {
  localStorage.removeItem(REMEMBERED_HOUSEHOLD);
}

export function isNodeId(nodeId: string): boolean {
  return /^[A-Za-z0-9_-]{27}$/.test(nodeId);
}

// One published entry, over GET, as the gateway itself used to ask it.
async function ask(base: string, entry: string, extra = "", within = 6000, signal?: AbortSignal): Promise<Record<string, unknown> | null> {
  const url = `${base}/entry?aid=${encodeURIComponent(LIFEDRIVE_APP_ID)}` +
    `&ver=${encodeURIComponent(LIFEDRIVE_APP_VERSION)}&entry=${encodeURIComponent(entry)}${extra}`;
  const began = performance.now();
  let result: Record<string, unknown> | null = null;
  try {
    const timeout = AbortSignal.timeout(within);
    const answer = await fetch(url, { signal: signal ? AbortSignal.any([signal, timeout]) : timeout });
    if (answer.ok) {
      const payload = await answer.json() as { success?: boolean; data?: Record<string, unknown> };
      result = payload.success === false ? null : payload.data ?? null;
    }
  } catch {
    result = null;
  }
  // Each address tried while finding a node is a step of a share link's wait.
  traceStep(`  ${entry} ${base.replace(/^http:\/\//, "")}${result ? "" : " (no answer)"}`, began);
  return result;
}

// Usable addresses, household first.
//
// A node advertises everything it is bound to. Loopback and link-local can only
// mean this browser's own machine, and 100.64/10 is the overlay range Tailscale
// hands out -- reachable only from inside it, a full timeout to discover
// otherwise. Other private addresses stay: reaching the node across the house is
// a first-class way to use LifeDrive, and LAN first means a router that hairpins
// its own public address cannot send local traffic out and back.
function routable(advertised: string[]): string[] {
  const lan: string[] = [], wide: string[] = [];
  for (const raw of advertised) {
    const address = raw.trim();
    if (!address) continue;
    const host = address.startsWith("[")
      ? address.slice(1, address.indexOf("]"))
      : address.split(":")[0];
    if (host === "::1" || host.startsWith("127.") || host.startsWith("169.254.")) continue;
    const octets = host.split(".").map(Number);
    if (octets.length === 4 && octets.every(part => Number.isInteger(part))) {
      if (octets[0] === 100 && octets[1] >= 64 && octets[1] <= 127) continue;
      if (octets[0] === 10 || (octets[0] === 192 && octets[1] === 168) ||
          (octets[0] === 172 && octets[1] >= 16 && octets[1] <= 31)) {
        lan.push(`http://${address}`);
        continue;
      }
    }
    wide.push(`http://${address}`);
  }
  return [...lan, ...wide];
}

// Whether an address answers as this node, rather than merely answering.
// 192.168.1.5 exists on every network, so away from home one may not fail but
// reply -- from a different machine.
async function respondsAsNode(base: string, nodeId: string, within = 6000): Promise<boolean> {
  const health = await ask(base, "health", "", within);
  return health?.status === "ok" && health?.node_id === nodeId;
}

// The first non-empty answer from `attempt`, trying four items at a time.
//
// One at a time, every dead address or silent seed cost its whole timeout before
// the next was even tried. A batch of four runs together and the first answer
// ends it; the next batch starts only when every item in the previous one came
// back empty. Items are in preference order, so an earlier batch is the more
// likely home. Mirrors the iOS app's NodeEndpoint. `attempt` must resolve, never
// reject: an empty string means no answer.
async function firstAnswer<T>(items: T[], attempt: (item: T) => Promise<string>): Promise<string> {
  for (let start = 0; start < items.length; start += 4) {
    const batch = items.slice(start, start + 4);
    const winner = await new Promise<string>(resolve => {
      let pending = batch.length;
      for (const item of batch) {
        void attempt(item).then(answer => {
          if (answer) resolve(answer);
          else if (--pending === 0) resolve("");
        });
      }
    });
    if (winner) return winner;
  }
  return "";
}

// The first address that answers as this node.
const firstResponding = (candidates: string[], nodeId: string, within = 6000) =>
  firstAnswer(candidates, async candidate => (await respondsAsNode(candidate, nodeId, within)) ? candidate : "");

/// Whether an address is on this network rather than out on the internet.
function isHouseholdAddress(base: string): boolean {
  const host = (() => { try { return new URL(base).hostname; } catch { return ""; } })();
  const octets = host.split(".").map(Number);
  if (octets.length !== 4 || !octets.every(part => Number.isInteger(part))) return false;
  return octets[0] === 10 || (octets[0] === 192 && octets[1] === 168) ||
    (octets[0] === 172 && octets[1] >= 16 && octets[1] <= 31);
}

// Whether this page reaches its node over the house network, which picks the
// node's LAN name for HTTPS downloads (nodeHTTPSDownloadOrigin).
function nodeOnHouseholdNetwork(): boolean {
  return isHouseholdAddress(resolvedNodeUrl);
}

// A working address is not the same as the right one.
//
// The first address to answer was remembered and then kept for good, so a
// browser that resolved its node once from outside the house went on using the
// public address while sitting next to it -- every file, every cover, out to
// the internet and back through the router. The node knows its own addresses,
// and it is already answering, so asking it costs one call: if a LAN address
// replies quickly, it is the better route by definition.
async function preferHouseholdRoute(reachable: string, nodeId: string): Promise<string> {
  if (isHouseholdAddress(reachable)) return reachable;
  const answer = await ask(reachable, "node_ips", `&node_id=${encodeURIComponent(nodeId)}`);
  const advertised = Array.isArray(answer?.addresses) ? answer.addresses as string[] : [];
  const local = routable(advertised).filter(isHouseholdAddress);
  // Short: an address on this network answers immediately or is not on it.
  const near = await firstResponding(local, nodeId, 1500);
  if (near) {
    localStorage.setItem(remembered(nodeId), near);
    return near;
  }
  return reachable;
}

// The same preference for a remembered public address, without holding up the
// requests already using it: a LAN route that answers takes over the ones after.
async function preferHouseholdRouteLater(cached: string, nodeId: string): Promise<void> {
  if (isHouseholdAddress(cached)) return;
  const better = await preferHouseholdRoute(cached, nodeId).catch(() => cached);
  if (better !== cached && foundNodeId === nodeId && resolvedNodeUrl === cached) resolvedNodeUrl = better;
}

const remembered = (nodeId: string) => `lifedrive.node.${nodeId}`;

// An HTTPS page cannot reach a node at all: every address Leither advertises is
// `http://host:port`, and a browser refuses to load one from a secure page. This
// is not a preference between two routes, it is the absence of the only route,
// so it is answered here rather than discovered as a string of failed fetches.
export const needsPlainHTTP = typeof window !== "undefined" && window.location.protocol === "https:";

async function findNode(nodeId: string, verifyCached = false): Promise<string> {
  if (needsPlainHTTP) return "";
  // A remembered address is the node's until a request there fails; refreshNode()
  // then forgets it. Checking it first cost a health call before the first request.
  const cached = localStorage.getItem(remembered(nodeId));
  if (cached && (!verifyCached || await respondsAsNode(cached, nodeId, 1500))) {
    void preferHouseholdRouteLater(cached, nodeId);
    return cached;
  }

  // Whatever the page's own bootstrap named, then the published entry hosts.
  // They are asked four at a time rather than in turn, so a seed that is down
  // does not hold up the ones behind it; the first that leads to a healthy
  // address ends the search.
  const entryHost = ["drive.lepan.org", "drive.lepan.org.cn"].includes(window.location.hostname)
    ? [window.location.origin] : [];
  const seeds = [...entryHost, ...(Array.isArray(param?.ips) ? param.ips.map(normalizeNode).filter(Boolean) : []),
                 ...entryNodes()];
  const candidate = await firstAnswer([...new Set(seeds)], async seed => {
    const answer = await ask(seed, "node_ips", `&node_id=${encodeURIComponent(nodeId)}`);
    const advertised = Array.isArray(answer?.addresses) ? answer.addresses as string[] : [];
    return firstResponding(routable(advertised), nodeId);
  });
  if (candidate) {
    localStorage.setItem(remembered(nodeId), candidate);
    // A seed only knows the addresses the DHT carries, which are the node's
    // public ones -- a node can answer with no LAN address at all. Taking that
    // answer as final sent a browser sitting next to its node out through the
    // router's hairpin: measured 36 s for a 4 MB upload chunk against 0.22 s on
    // the LAN address. The node itself lists its LAN addresses, so ask it,
    // exactly as a remembered address is re-checked.
    return preferHouseholdRoute(candidate, nodeId);
  }
  return "";
}

// Called once a device identity is known.
//
// The page origin is kept when it is already this household's node -- localhost,
// a LAN address or .local, which is how an owner reaches their own node from
// inside the house. Anything else means the client is shared rather than the
// owner's node, and the node has to be found.
const resolvingNodes = new Map<string, Promise<string>>();
export async function useNode(nodeId: string): Promise<void> {
  if (isNodeAddress(window.location.hostname)) return;
  if (!isNodeId(nodeId)) { resolvedNodeUrl = ""; resolvedNodeId = ""; foundNodeId = ""; return; }
  // Every request calls this. Once the node is found, keep its address: looking
  // it up again cost a health check and a node_ips call before each request.
  // refreshNode() asks for a new lookup when the node stops answering there.
  if (foundNodeId === nodeId && resolvedNodeUrl) return;
  let pending = resolvingNodes.get(nodeId);
  if (!pending) {
    pending = findNode(nodeId).finally(() => resolvingNodes.delete(nodeId));
    resolvingNodes.set(nodeId, pending);
  }
  // While the node is looked up again, its last address stays in place: requests
  // started meanwhile wait for the lookup instead of finding no address, and if
  // nothing better answers, the last address is still the node's.
  const last = resolvedNodeId === nodeId ? resolvedNodeUrl : "";
  resolvedNodeId = nodeId;
  const found = await pending;
  resolvedNodeUrl = found || last;
  foundNodeId = found ? nodeId : "";
}

// A public share page has no paired household. Verify the sender before
// handing its share token to the node used by previews, uploads and downloads.
export async function useShareNode(nodeId: string): Promise<void> {
  if (!isNodeId(nodeId)) throw new Error("lifedrive.share.node_unreachable");
  const origin = window.location.origin;
  let sender = "";
  if (needsPlainHTTP) {
    const gateway = `${origin}/n/${nodeId}`;
    if (origin === "https://gw.lepan.org" && location.pathname === `/n/${nodeId}/entry`
        && await respondsAsNode(gateway, nodeId)) sender = gateway;
  } else {
    sender = isNodeAddress(window.location.hostname) && await respondsAsNode(origin, nodeId, 1500)
      ? origin
      : await findNode(nodeId, true);
  }
  if (!sender) throw new Error("lifedrive.share.node_unreachable");
  resolvedNodeUrl = sender;
  resolvedNodeId = nodeId;
  foundNodeId = nodeId;
}

export function nodeUrl(): string {
  return resolvedNodeUrl;
}

export function isPublicShareGateway(): boolean {
  return /^https:\/\/gw\.lepan\.org\/n\/[A-Za-z0-9_-]{27}$/.test(resolvedNodeUrl);
}

function httpsDownloadOrigin(value: unknown): string {
  if (typeof value !== "string") return "";
  try {
    const url = new URL(value);
    if (url.protocol === "https:" && !url.username && !url.password &&
        url.pathname === "/" && !url.search && !url.hash) return url.origin;
  } catch { /* ignore an invalid operator setting */ }
  return "";
}

async function shareNodeAddresses(signal?: AbortSignal) {
  const nodeId = resolvedNodeId;
  if (!isPublicShareGateway() || !isNodeId(nodeId)) return null;
  const response = await ask(resolvedNodeUrl, "node_ips", `&node_id=${encodeURIComponent(nodeId)}`, 6000, signal);
  return response?.node_id === nodeId && resolvedNodeId === nodeId ? response : null;
}

function publicShareHTTPOrigin(value: unknown): string {
  const advertised = Array.isArray(value)
    ? value.filter((address): address is string => typeof address === "string")
    : [];
  const addresses = [...new Set(routable(advertised)
    .filter(address => /^http:\/\/(?:\d+(?:\.\d+){3}|\[[0-9a-f:]+\]):\d+$/i.test(address))
    .map(normalizeNode).filter(Boolean))];
  const publicIPv4 = addresses.find(address => {
    if (isHouseholdAddress(address)) return false;
    const host = new URL(address).hostname;
    if (host.startsWith("[")) return false;
    const [a, b, c] = host.split(".").map(Number);
    return a > 0 && a < 224 && a !== 127 && !(a === 169 && b === 254) &&
      !(a === 100 && b >= 64 && b <= 127) && !(a === 26 && b === 26 && c === 26) &&
      !(a === 198 && (b === 18 || b === 19));
  });
  const publicIPv6 = addresses.find(address => /^http:\/\/\[[23][0-9a-f]{3}:/i.test(address) &&
    !/^http:\/\/\[2001:(?:0?:|db8:)/i.test(address));
  return publicIPv4 || publicIPv6 || "";
}

// Where a public visitor saves a published share's file from the sender's node:
// Leither's own /mm/ route on its Leither port. An empty answer means the node
// has no direct route.
export async function shareDownloadOrigin(signal?: AbortSignal): Promise<string> {
  const response = await shareNodeAddresses(signal);
  return response ? publicShareHTTPOrigin(response.addresses) : "";
}

// Saves a shared download from the node at base (an origin, or the node URL
// this page uses). From another origin the browser goes to the node's own
// /entry page, which saves it; see sharedDownload.ts.
export function startSharedDownload(base: string, download: SharedDownload) {
  const page = new URL(`${base.replace(/\/$/, "")}/entry`);
  page.search = new URLSearchParams({ aid: LIFEDRIVE_APP_ID, ver: LIFEDRIVE_APP_VERSION }).toString();
  if (!sharedDownloadHref(page, download)) throw new Error("Invalid download");
  if (page.origin === location.origin) {
    startNodeDownload(sharedDownloadHref(page, download), download.name);
    return;
  }
  page.hash = sharedDownloadHash(download);
  location.assign(page.href);
}

// Visit an HTTP node as a top-level page so the file picker and upload requests
// use the node's own origin. The share token stays in the fragment.
export async function shareUploadPage(token: string): Promise<string> {
  const response = await shareNodeAddresses();
  const origin = publicShareHTTPOrigin(response?.addresses);
  if (!origin || !response) return "";
  const page = new URL("/entry", origin);
  page.search = new URLSearchParams({
    aid: LIFEDRIVE_APP_ID, ver: LIFEDRIVE_APP_VERSION, n: String(response.node_id),
  }).toString();
  page.hash = `share=${token}`;
  return page.href;
}

// Who answers at the node's resolved address: this node, some other machine
// (the node's IP has changed and something else now has the old one), or
// nothing, which proves neither. Asks the LifeDrive health entry, which names
// the node it runs on.
export async function whoAnswersAtNode(within = 6000): Promise<"node" | "other" | "none"> {
  if (isNodeAddress(window.location.hostname) || !resolvedNodeUrl || !isNodeId(resolvedNodeId)) return "none";
  const url = `${resolvedNodeUrl}/entry?aid=${encodeURIComponent(LIFEDRIVE_APP_ID)}` +
    `&ver=${encodeURIComponent(LIFEDRIVE_APP_VERSION)}&entry=health`;
  let answer: Response;
  try { answer = await fetch(url, { signal: AbortSignal.timeout(within) }); } catch { return "none"; }
  let payload: { data?: { node_id?: unknown } } | null;
  try { payload = await answer.json(); } catch { return "other"; }
  const answered = payload?.data?.node_id;
  if (typeof answered !== "string" || answered === "") return answer.ok ? "none" : "other";
  return answered === resolvedNodeId ? "node" : "other";
}

// The node's IP changes over time, and this browser keeps the address it
// resolved for the whole session. When something else answers there, forget
// the remembered address and discover the node's current one, exactly as a
// fresh page load would.
export async function refreshNode(): Promise<void> {
  if (isNodeAddress(window.location.hostname)) return;
  if (!isNodeId(resolvedNodeId)) return;
  localStorage.removeItem(remembered(resolvedNodeId));
  foundNodeId = "";
  await useNode(resolvedNodeId);
}

// A download ticket streamed by the node's HTTPS download relay (download_relay.go in the
// identity service): a Files or Backups ZIP, one file as itself, or a network-drive share's file
// or folder. The browser saves it as it arrives, of any size, and can resume it; nothing passes
// through JavaScript.
export function relayDownloadUrl(origin: string, ticket: string): string {
  if (!httpsDownloadOrigin(origin + "/") || !/^[A-Za-z0-9_-]{43}$/.test(ticket)) throw new Error("Invalid download address");
  return `${origin}/lifedrive/download/${ticket}`;
}

// The node's HTTPS download origin, when it has a certificate and advertises one
// (lifeDrive.download-https.json, returned by node_ips as download_https): its LAN name while
// this page reaches the node at a LAN address, its public name otherwise. Empty without one;
// callers then read over the Leither port.
export async function nodeHTTPSDownloadOrigin(signal?: AbortSignal): Promise<string> {
  const nodeId = resolvedNodeId;
  if (!isNodeId(nodeId)) return "";
  const response = await ask(resolvedNodeUrl, "node_ips", `&node_id=${encodeURIComponent(nodeId)}`, 6000, signal);
  if (response?.node_id !== nodeId) return "";
  const tls = response.download_https as { remote?: unknown; lan?: unknown } | undefined;
  const lan = Array.isArray(tls?.lan) ? tls.lan.map(httpsDownloadOrigin).find(Boolean) ?? "" : "";
  return (nodeOnHouseholdNetwork() && lan) || httpsDownloadOrigin(tls?.remote);
}
export function startNodeDownload(url: string, name: string) {
  const link = document.createElement("a"); link.href = url; link.download = name; link.referrerPolicy = "no-referrer";
  document.body.append(link); link.click(); link.remove();
}

// Where another node is, without making it this browser's node. A link someone
// shared resolves on the sender's node while this page keeps talking to its own.
// `fresh` forgets the remembered address first, once a request there has failed.
export function locateNode(nodeId: string, fresh = false): Promise<string> {
  if (!isNodeId(nodeId)) return Promise.resolve("");
  if (fresh) localStorage.removeItem(remembered(nodeId));
  return findNode(nodeId);
}

export const LEITHER_NODE_URL = BOOTSTRAP_NODE_URL;

export function requireLeitherRuntime(): void {
  if (!LIFEDRIVE_APP_ID || !resolvedNodeUrl) {
    throw new Error("lifedrive.bootstrap.unavailable");
  }
}
