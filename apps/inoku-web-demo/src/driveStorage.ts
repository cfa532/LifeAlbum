import { t } from "./i18n";
export { LIFEDRIVE_APP_ID } from "./leitherRuntime";

const STATE_KEY = "inoku.lifedrive.web.v1";
const DATABASE_NAME = "inoku-lifedrive";
const DATABASE_VERSION = 1;
const BLOB_STORE = "file-blobs";

export function loadDriveState<T>(): T | null {
  try {
    const value = window.localStorage.getItem(STATE_KEY);
    return value ? (JSON.parse(value) as T) : null;
  } catch {
    return null;
  }
}

export function saveDriveState(value: unknown): void {
  window.localStorage.setItem(STATE_KEY, JSON.stringify(value));
}

function openDatabase(): Promise<IDBDatabase> {
  return new Promise((resolve, reject) => {
    const request = window.indexedDB.open(DATABASE_NAME, DATABASE_VERSION);
    request.onupgradeneeded = () => {
      const database = request.result;
      if (!database.objectStoreNames.contains(BLOB_STORE)) {
        database.createObjectStore(BLOB_STORE);
      }
    };
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error ?? new Error(t("Unable to open local file storage.")));
  });
}

export async function putFileBlob(id: string, blob: Blob): Promise<void> {
  const database = await openDatabase();
  await new Promise<void>((resolve, reject) => {
    const transaction = database.transaction(BLOB_STORE, "readwrite");
    transaction.objectStore(BLOB_STORE).put(blob, id);
    transaction.oncomplete = () => resolve();
    transaction.onerror = () => reject(transaction.error ?? new Error(t("Unable to save the file.")));
  });
  database.close();
}

export async function getFileBlob(id: string): Promise<Blob | null> {
  const database = await openDatabase();
  const value = await new Promise<Blob | null>((resolve, reject) => {
    const transaction = database.transaction(BLOB_STORE, "readonly");
    const request = transaction.objectStore(BLOB_STORE).get(id);
    request.onsuccess = () => resolve((request.result as Blob | undefined) ?? null);
    request.onerror = () => reject(request.error ?? new Error(t("Unable to read the file.")));
  });
  database.close();
  return value;
}

export async function deleteFileBlob(id: string): Promise<void> {
  const database = await openDatabase();
  await new Promise<void>((resolve, reject) => {
    const transaction = database.transaction(BLOB_STORE, "readwrite");
    transaction.objectStore(BLOB_STORE).delete(id);
    transaction.oncomplete = () => resolve();
    transaction.onerror = () => reject(transaction.error ?? new Error(t("Unable to remove the file.")));
  });
  database.close();
}
