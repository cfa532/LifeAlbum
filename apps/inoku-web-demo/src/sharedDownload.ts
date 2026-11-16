// A file in a published share is saved from a page on the sender node's own
// origin. Leither serves it there itself, on its own port, so the bytes never
// pass through the gateway; and the browser takes the file name from the page,
// because a download started across origins would be opened rather than saved,
// or blocked from an HTTPS page as insecure.
export type SharedDownload = { path: string; name: string };

const SHARE_PATH = /^\/mm\/[A-Za-z0-9_-]{27}:last\/[^?#]*$/;

// The address of the file, beside an /entry page on the node.
export function sharedDownloadHref(page: URL, download: SharedDownload): string {
  if (!SHARE_PATH.test(download.path)) return "";
  const url = new URL(page.href);
  url.hash = "";
  url.search = "";
  url.pathname = url.pathname.replace(/\/entry$/, "") + download.path;
  return url.href;
}

// The download a page was opened for, carried in its fragment so it never
// reaches a server log.
export function sharedDownloadFromHash(hash: string): SharedDownload | null {
  const values = new URLSearchParams(hash.replace(/^#/, ""));
  const path = values.get("path"), name = values.get("name");
  return path === null || name === null ? null : { path, name };
}

export function sharedDownloadHash(download: SharedDownload): string {
  return new URLSearchParams({ path: download.path, name: download.name }).toString();
}
