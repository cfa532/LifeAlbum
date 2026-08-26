const DEVELOPMENT_APP_ID = "FKI2uZtAp6ZjUeecxQ4PvBq4bvK";
const DEVELOPMENT_NODE = "http://192.168.99.1:8002";
const DEFAULT_STREAM_PORT = "8011";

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

function servingNode(param: LeitherBootstrap | null): string {
  if (param && Array.isArray(param.ips)) {
    const index = typeof param.CurNode === "number" ? param.CurNode : 0;
    const selected = normalizeNode(param.ips[index]);
    if (selected) return selected;
    for (const address of param.ips) {
      const candidate = normalizeNode(address);
      if (candidate) return candidate;
    }
  }
  if (/^https?:$/.test(window.location.protocol) && window.location.port) {
    return window.location.origin;
  }
  return "";
}

function streamNode(nodeUrl: string): string {
  const configuredPort = text(import.meta.env.VITE_LIFEDRIVE_STREAM_PORT) || DEFAULT_STREAM_PORT;
  const url = new URL(nodeUrl);
  url.port = configuredPort;
  return url.origin;
}

const param = bootstrap();
const runtimeAppId = text(param?.aid) || text(param?.mid) || appIdFromLocation();
const runtimeNode = servingNode(param);

export const LIFEDRIVE_APP_ID = runtimeAppId || (import.meta.env.DEV ? DEVELOPMENT_APP_ID : "");
export const LEITHER_NODE_URL = runtimeNode || (import.meta.env.DEV ? DEVELOPMENT_NODE : "");
export const LIFEDRIVE_STREAM_URL = LEITHER_NODE_URL ? streamNode(LEITHER_NODE_URL) : "";

export function requireLeitherRuntime(): void {
  if (!LIFEDRIVE_APP_ID || !LEITHER_NODE_URL) {
    throw new Error("lifedrive.bootstrap.unavailable");
  }
}
