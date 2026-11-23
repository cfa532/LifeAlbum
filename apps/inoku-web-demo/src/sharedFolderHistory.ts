// A shared-folder page shows its sub-folders in place. Without history entries of its own,
// the browser's Back left the page and opened the link again from the top. Each folder
// opened from the list now adds an entry holding its path, so Back and Forward step through
// folders, and a reload stays in the folder it showed.
const key = "lifedriveSharedPath";

/** The folder this history entry shows, or "/" for the entry the link itself opened. */
export function sharedFolderPath(): string {
  const state = history.state as Record<string, unknown> | null;
  const path = state && typeof state === "object" ? state[key] : undefined;
  return typeof path === "string" ? path : "/";
}

/** Records a folder the visitor opened, keeping the page's URL and any other state. */
export function pushSharedFolder(path: string) {
  const state = history.state && typeof history.state === "object" ? history.state : {};
  history.pushState({ ...state, [key]: path }, "");
}

/** Calls show with the folder of the entry Back or Forward lands on; returns the remover. */
export function onSharedFolderPop(show: (path: string) => void) {
  const listener = () => show(sharedFolderPath());
  addEventListener("popstate", listener);
  return () => removeEventListener("popstate", listener);
}
