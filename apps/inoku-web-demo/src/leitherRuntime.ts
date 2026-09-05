const DEVELOPMENT_APP_ID = "FKI2uZtAp6ZjUeecxQ4PvBq4bvK";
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
const runtimeAppId = text(param?.aid) || text(param?.mid) || appIdFromLocation();
const runtimeNode = servingNode(param);

// A Leither domain bootstrap and the node's own /entry response both carry the
// application version. Honour it instead of always asking for "last" so a
// specific published version can be addressed.
const runtimeVersion = text((param as { ver?: unknown } | null)?.ver) ||
  new URLSearchParams(window.location.search).get("ver") || "";

export const LIFEDRIVE_APP_VERSION = runtimeVersion || "last";
export const LIFEDRIVE_APP_ID = runtimeAppId || (import.meta.env.DEV ? DEVELOPMENT_APP_ID : "");
export const LEITHER_NODE_URL = runtimeNode || (import.meta.env.DEV ? DEVELOPMENT_NODE : "");

export function requireLeitherRuntime(): void {
  if (!LIFEDRIVE_APP_ID || !LEITHER_NODE_URL) {
    throw new Error("lifedrive.bootstrap.unavailable");
  }
}
