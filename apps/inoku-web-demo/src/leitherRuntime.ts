// The one published LifeDrive application, authored by the publisher key and
// synced by every node that runs it. A Leither bootstrap or an explicit ?aid=
// still wins, so a test build can be addressed directly, but the shared client
// needs no query string to know which application it is.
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
  // No port test: a page served on 443 or 80 has an empty location.port, and
  // requiring one left the node address empty on exactly the public HTTPS
  // addresses LifeDrive hands out.
  if (/^https?:$/.test(window.location.protocol)) {
    return window.location.origin;
  }
  return "";
}

const param = bootstrap();
// A Leither node injects window.getParam into the page it serves. Its absence
// means this client is the shared one, hosted as static files by something that
// is not anybody's drive -- so its origin must never be used as a node.
const servedByLeitherNode = param !== null;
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
// is the shared client, not anybody's data, so the node has to be resolved per
// owner instead.
//
// The identity file already carries the answer. Its public_username is the name
// registered for that household, and the registry owns the DNS record for
// <username>.inoku.uk. Nothing has to be looked up at sign-in, and moving a
// household to another node is repointing that record rather than reissuing
// every identity.
const HOME_NODE_SUFFIX = "inoku.uk";
let resolvedNodeUrl = BOOTSTRAP_NODE_URL;

export function homeNodeUrl(publicUsername: string): string {
  const label = publicUsername.trim().toLowerCase();
  if (!/^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/.test(label)) return "";
  return `https://${label}.${HOME_NODE_SUFFIX}`;
}

// Called once a device identity is known.
//
// The page origin is kept when it is already this household's node -- either the
// registered name itself, or a direct address such as localhost or a LAN IP,
// which is how an owner reaches their own node without leaving the house.
// Redirecting those to the public name would break local access and route
// household traffic out to the internet and back.
//
// Any other origin means the client is shared rather than the owner's node, and
// the node has to be addressed by its registered name.
export function useHomeNode(publicUsername: string): void {
  const home = homeNodeUrl(publicUsername);
  const here = window.location.hostname;
  const isDirectAddress = here === "localhost" || /^\d{1,3}(\.\d{1,3}){3}$/.test(here) || here.endsWith(".local") || here === "[::1]";
  if (home && (isDirectAddress || here === new URL(home).hostname)) return;
  // The shared client has no node of its own. If the identity does not name one
  // the request has nowhere legitimate to go, and the page origin is the wrong
  // answer: it would send this household's drive calls to the machine that
  // happens to host the client. Leave the node unresolved so
  // requireLeitherRuntime reports it instead.
  if (!home && !servedByLeitherNode) {
    resolvedNodeUrl = "";
    return;
  }
  if (!home) return;
  resolvedNodeUrl = home;
}

export function nodeUrl(): string {
  return resolvedNodeUrl;
}

export const LEITHER_NODE_URL = BOOTSTRAP_NODE_URL;

export function requireLeitherRuntime(): void {
  if (!LIFEDRIVE_APP_ID || !resolvedNodeUrl) {
    throw new Error("lifedrive.bootstrap.unavailable");
  }
}
