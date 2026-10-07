<script setup lang="ts">
// Read-only browsing of the SMB drives linked to this household. The node is the SMB client, so
// this works from any network the browser can reach the node from. Linking, renaming and removing
// a drive is done in a native app; the node refuses a browser those requests.
import { computed, onBeforeUnmount, onMounted, ref, watch } from "vue";
import { ArrowDownWideNarrow, ArrowUpNarrowWide, ChevronRight, Download, Grid2X2, HardDrive, LayoutList, Play, RefreshCw, SlidersHorizontal, X } from "lucide-vue-next";
import { t, language } from "./i18n";
import { fileBadge, fileIcon, fileKind, fileVisualClass, formatSize, type Kind } from "./fileVisuals";
import { canStreamNetworkMedia, browseNetwork, listNetworkDrives, modifiedAt, networkThumbnail, readNetworkFile, type NetworkDrive, type NetworkEntry } from "./networkDrives";
import FilePagination from "./FilePagination.vue";
import NetworkMediaPlayer from "./NetworkMediaPlayer.vue";

const emit = defineEmits<{ notify: [message: string] }>();
const drives = ref<NetworkDrive[]>([]);
const drivesLoading = ref(true), drivesError = ref("");
const drive = ref<NetworkDrive | null>(null);
const path = ref("/");
const entries = ref<NetworkEntry[]>([]);
const loading = ref(false), error = ref("");
const thumbs = ref<Record<string, string>>({});
const viewMode = ref<"grid" | "list">("grid");
const sortBy = ref("Recently modified"), ascending = ref(false);
const page = ref(1), pageSize = ref(48);
const preview = ref<{ entry: NetworkEntry; kind: Kind; url: string; failure: string; streaming: boolean } | null>(null);
const busy = ref("");
let run = 0, previewRun = 0, previewAbort: AbortController | undefined;

const kindOf = (entry: NetworkEntry): Kind => entry.folder ? "folder" : fileKind(entry.name);
const segments = computed(() => {
  let walked = "";
  return path.value.split("/").filter(Boolean).map(name => ({ name, path: walked += "/" + name }));
});
// Folders first, then the chosen key in the chosen direction, with the name breaking ties.
const sorted = computed(() => {
  const direction = ascending.value ? 1 : -1;
  const compare = (a: NetworkEntry, b: NetworkEntry) => sortBy.value === "Size" ? a.size - b.size
    : sortBy.value === "Type" ? kindOf(a).localeCompare(kindOf(b))
    : sortBy.value === "Name" ? 0 : modifiedAt(a) - modifiedAt(b);
  return [...entries.value].sort((a, b) => {
    if (a.folder !== b.folder) return a.folder ? -1 : 1;
    return (compare(a, b) || a.name.localeCompare(b.name, language.value, { numeric: true })) * direction;
  });
});
const paged = computed(() => sorted.value.slice((page.value - 1) * pageSize.value, page.value * pageSize.value));
const dateOf = (entry: NetworkEntry) => modifiedAt(entry) ? new Date(modifiedAt(entry)).toLocaleDateString(language.value) : "—";

async function loadDrives() {
  drivesLoading.value = true; drivesError.value = "";
  try { drives.value = await listNetworkDrives(); }
  catch (failure) { drivesError.value = (failure as Error).message; }
  finally { drivesLoading.value = false; }
}
async function loadFolder() {
  const current = drive.value, requested = path.value, mine = ++run;
  if (!current) return;
  loading.value = true; error.value = "";
  try {
    const listed = await browseNetwork(current, requested);
    if (mine !== run) return;
    entries.value = listed; page.value = 1;
    void loadThumbnails(mine);
  } catch (failure) {
    if (mine !== run) return;
    entries.value = []; error.value = t((failure as Error).message);
    // A removed connection leaves the list rather than a dead folder.
    if ((failure as Error).message === "Network drive not found.") { drive.value = null; void loadDrives(); }
  } finally { if (mine === run) loading.value = false; }
}
// Covers for the page on screen only: each one costs the node a read of the original the first time.
async function loadThumbnails(mine: number) {
  const current = drive.value;
  const wanted = paged.value.filter(entry => !entry.folder && ["image", "video"].includes(kindOf(entry)) && !thumbs.value[entry.path] && entry.size > 0);
  await Promise.all(wanted.map(async entry => {
    try {
      const cover = await networkThumbnail(current!, entry);
      if (mine === run && cover.status === "ready") thumbs.value = { ...thumbs.value, [entry.path]: cover.url };
    } catch { /* the file icon stays */ }
  }));
}
function openDrive(next: NetworkDrive) { drive.value = next; path.value = "/"; thumbs.value = {}; void loadFolder(); }
function navigate(next: string) { path.value = next; void loadFolder(); }
function leave() { run++; drive.value = null; entries.value = []; thumbs.value = {}; closePreview(); forgetKept(); void loadDrives(); }
watch([page, pageSize, sortBy, ascending], () => { void loadThumbnails(run); });

const MIME: Record<string, string> = { jpg: "image/jpeg", jpeg: "image/jpeg", png: "image/png", gif: "image/gif", webp: "image/webp", bmp: "image/bmp", avif: "image/avif", svg: "image/svg+xml",
  mp4: "video/mp4", m4v: "video/mp4", mov: "video/quicktime", webm: "video/webm", mkv: "video/x-matroska", mp3: "audio/mpeg", m4a: "audio/mp4", aac: "audio/aac", wav: "audio/wav", ogg: "audio/ogg", flac: "audio/flac", opus: "audio/ogg", pdf: "application/pdf" };
const mimeOf = (name: string) => MIME[name.toLowerCase().split(".").pop() ?? ""] ?? "application/octet-stream";
// Non-streamable formats still use a bounded whole-file preview. MP4 playback reads ranges.
const previewLimit = (kind: Kind) => kind === "video" || kind === "audio" ? 512 * 1024 * 1024 : 128 * 1024 * 1024;

// A file already read is kept (the latest, up to 192 MiB), so opening it again shows it at once
// instead of reading it from the node again. A file too large to keep is released when closed.
const KEEP_BYTES = 192 * 1024 * 1024;
const kept = new Map<string, { blob: Blob; url: string }>();
let keptBytes = 0;
const keyOf = (entry: NetworkEntry) => `${drive.value?.id}:${entry.path}:${entry.version}`;
function keep(key: string, blob: Blob, url: string) {
  if (blob.size > KEEP_BYTES) return false;
  kept.set(key, { blob, url }); keptBytes += blob.size;
  for (const [oldest, value] of kept) {
    if (keptBytes <= KEEP_BYTES || oldest === key) break;
    URL.revokeObjectURL(value.url); keptBytes -= value.blob.size; kept.delete(oldest);
  }
  return true;
}
function forgetKept() { kept.forEach(value => URL.revokeObjectURL(value.url)); kept.clear(); keptBytes = 0; }
function closePreview() {
  previewRun++; previewAbort?.abort(); previewAbort = undefined;
  // Only a file that was not kept owns its address.
  if (preview.value?.url && ![...kept.values()].some(value => value.url === preview.value?.url)) URL.revokeObjectURL(preview.value.url);
  preview.value = null;
}
async function open(entry: NetworkEntry, wholeFile = false) {
  const kind = kindOf(entry);
  if (kind === "folder") return navigate(entry.path);
  if (!["image", "video", "audio", "pdf"].includes(kind)) return download(entry);
  closePreview();
  const abort = previewAbort = new AbortController(), mine = previewRun, key = keyOf(entry);
  // The ref hands back a reactive proxy, never the object stored in it, so a run counter, not
  // object identity, says whether this preview is still the one on screen.
  const current = () => mine === previewRun && preview.value ? preview.value : null;
  const streaming = !wholeFile && (kind === "video" || kind === "audio") && canStreamNetworkMedia(entry.name);
  const held = kept.get(key);
  if (held) { kept.delete(key); kept.set(key, held); }
  preview.value = { entry, kind, streaming, url: held?.url ?? "", failure: !streaming && entry.size > previewLimit(kind) ? t("This file is too large to open in the browser. Download it instead.") : "" };
  // The photo loads behind its cover with no spinner or progress; only a failure is shown.
  if (streaming || held || preview.value.failure) return;
  try {
    const blob = await readNetworkFile(drive.value!, entry, () => {}, abort.signal);
    const shown = current();
    const url = URL.createObjectURL(blob.slice(0, blob.size, mimeOf(entry.name)));
    if (!shown) { URL.revokeObjectURL(url); return; }
    keep(key, blob, url);
    shown.url = url;
  } catch (failure) { const shown = current(); if (shown && !abort.signal.aborted) shown.failure = t((failure as Error).message); }
}
function streamFailed(message: string) {
  const shown = preview.value;
  if (!shown) return;
  // Some browsers can decode a format natively but cannot accept it through MSE.
  // Preserve the old preview for small files, without downloading a large video.
  if (message === t("This browser cannot play this media format. Download it instead.") && shown.entry.size <= previewLimit(shown.kind)) void open(shown.entry, true);
  else shown.failure = message;
}
async function download(entry: NetworkEntry) {
  if (busy.value) return;
  busy.value = t("Downloading {0} · {1}%", entry.name, 0);
  try {
    const blob = await readNetworkFile(drive.value!, entry, (done, total) => { busy.value = t("Downloading {0} · {1}%", entry.name, Math.round(done / Math.max(1, total) * 100)); });
    const url = URL.createObjectURL(blob), link = document.createElement("a");
    link.href = url; link.download = entry.name; document.body.append(link); link.click(); link.remove();
    setTimeout(() => URL.revokeObjectURL(url), 60_000);
    emit("notify", t("Saved {0}", entry.name));
  } catch (failure) { emit("notify", t((failure as Error).message)); }
  finally { busy.value = ""; }
}
onMounted(loadDrives);
onBeforeUnmount(() => { run++; closePreview(); forgetKept(); });
</script>

<template>
  <section class="page inner-page">
    <div class="page-title-row">
      <div>
        <h1>{{ drive ? drive.name : t("Network drives") }}</h1>
        <p>{{ t("Read-only shared folders on your node’s network. Add, rename or remove connections in the mobile app.") }}</p>
      </div>
      <button v-if="drive" class="secondary-button" @click="leave">{{ t("Network drives") }}</button>
    </div>
    <p v-if="busy" class="field-help" role="status">{{ busy }}</p>

    <template v-if="!drive">
      <p v-if="drivesError" class="capacity-error" role="alert">{{ drivesError }}</p>
      <div v-if="drivesLoading && !drives.length" class="empty-state roomy-empty" role="status"><RefreshCw :size="25" class="preview-spinner" /><p>{{ t("Loading network drives…") }}</p></div>
      <div v-else-if="!drives.length && !drivesError" class="empty-state"><h3>{{ t("No network drives linked yet.") }}</h3></div>
      <div v-else class="file-grid">
        <article v-for="item in drives" :key="item.id" class="file-card" tabindex="0" @click="openDrive(item)" @keydown.enter="openDrive(item)">
          <div class="thumbnail folder-new"><HardDrive :size="48" /></div>
          <div class="file-card-copy"><strong>{{ item.name }}</strong><span>{{ item.host }} / {{ item.share }}</span></div>
        </article>
      </div>
    </template>

    <template v-else>
      <div class="browser-heading compact-browser-heading">
        <div class="breadcrumbs">
          <button class="network-crumb" :title="drive.name" @click="navigate('/')">{{ drive.name }}</button>
          <template v-for="segment in segments" :key="segment.path">
            <ChevronRight :size="14" />
            <button class="network-crumb" :title="segment.name" @click="navigate(segment.path)">{{ segment.name }}</button>
          </template>
        </div>
        <div class="browser-tools">
          <button class="icon-button" :disabled="loading" :aria-label="t('Refresh this folder')" :title="t('Refresh')" @click="loadFolder"><RefreshCw :size="16" :class="{ 'preview-spinner': loading }" /></button>
          <label class="sort-control"><SlidersHorizontal :size="16" />
            <select v-model="sortBy" :aria-label="t('Sort files')">
              <option value="Recently modified">{{ t("Recently modified") }}</option><option value="Name">{{ t("Name") }}</option>
              <option value="Size">{{ t("Size") }}</option><option value="Type">{{ t("Type") }}</option>
            </select>
          </label>
          <button class="icon-button" :aria-label="ascending ? t('Sort ascending') : t('Sort descending')" :title="ascending ? t('Ascending') : t('Descending')" @click="ascending = !ascending">
            <ArrowUpNarrowWide v-if="ascending" :size="16" /><ArrowDownWideNarrow v-else :size="16" />
          </button>
          <div class="view-toggle">
            <button :aria-label="t('Grid view')" :class="{ active: viewMode === 'grid' }" @click="viewMode = 'grid'"><Grid2X2 :size="17" /></button>
            <button :aria-label="t('List view')" :class="{ active: viewMode === 'list' }" @click="viewMode = 'list'"><LayoutList :size="18" /></button>
          </div>
        </div>
      </div>
      <p v-if="error" class="capacity-error" role="alert">{{ error }}</p>
      <FilePagination v-if="entries.length > 25" :page="page" :page-size="pageSize" :total="entries.length" @page="page = $event" @page-size="pageSize = $event; page = 1" />
      <div v-if="loading && !entries.length" class="empty-state roomy-empty" role="status"><RefreshCw :size="25" class="preview-spinner" /><p>{{ t("Loading this folder…") }}</p></div>
      <div v-else-if="!entries.length && !error" class="empty-state"><h3>{{ t("This folder is empty") }}</h3></div>
      <div v-else-if="viewMode === 'grid'" class="file-grid">
        <article v-for="entry in paged" :key="entry.path" class="file-card" tabindex="0" @click="open(entry)" @keydown.enter="open(entry)">
          <div class="thumbnail" :class="fileVisualClass(entry.name, kindOf(entry))" :data-file-badge="fileBadge(entry.name, kindOf(entry))">
            <img v-if="thumbs[entry.path]" class="content-thumbnail" :src="thumbs[entry.path]" :alt="entry.name" />
            <component :is="fileIcon(entry.name, kindOf(entry))" v-else :size="48" />
            <span v-if="kindOf(entry) === 'video' || kindOf(entry) === 'audio'" class="media-cover-play"><Play :size="21" fill="currentColor" /></span>
          </div>
          <div class="file-card-copy"><strong>{{ entry.name }}</strong><span>{{ entry.folder ? t("Folder") : formatSize(entry.size) }}</span></div>
        </article>
      </div>
      <div v-else class="file-list">
        <div class="file-list-head"><span>{{ t("Name") }}</span><span>{{ t("Modified") }}</span><span>{{ t("Size") }}</span><span></span></div>
        <div v-for="entry in paged" :key="entry.path" class="file-row file-row-functional">
          <button class="row-main-button" @click="open(entry)">
            <span class="row-name">
              <span class="row-icon" :class="fileVisualClass(entry.name, kindOf(entry))" :data-file-badge="fileBadge(entry.name, kindOf(entry))">
                <img v-if="thumbs[entry.path]" class="row-thumbnail" :src="thumbs[entry.path]" :alt="entry.name" />
                <component :is="fileIcon(entry.name, kindOf(entry))" v-else :size="28" />
              </span>
              <strong>{{ entry.name }}</strong>
            </span>
            <span>{{ dateOf(entry) }}</span><span>{{ entry.folder ? t("Folder") : formatSize(entry.size) }}</span><span class="row-status"></span>
          </button>
        </div>
      </div>
      <FilePagination v-if="entries.length > 25" :page="page" :page-size="pageSize" :total="entries.length" @page="page = $event" @page-size="pageSize = $event; page = 1" />
    </template>

    <div v-if="preview" class="modal-backdrop preview-backdrop" @click.self="closePreview">
      <section class="preview-modal" role="dialog" aria-modal="true" :aria-label="t('Preview {0}', preview.entry.name)">
        <header class="preview-header">
          <div><small>{{ formatSize(preview.entry.size) }}</small><h2>{{ preview.entry.name }}</h2></div>
          <div class="preview-header-actions">
            <button class="preview-action" :disabled="!!busy" @click="download(preview.entry)"><Download :size="18" />{{ t("Download") }}</button>
            <button class="preview-close" :aria-label="t('Close preview')" @click="closePreview"><X :size="23" /></button>
          </div>
        </header>
        <div class="preview-stage">
          <div v-if="preview.failure" class="preview-placeholder"><h3>{{ preview.entry.name }}</h3><p>{{ preview.failure }}</p></div>
          <NetworkMediaPlayer v-else-if="preview.streaming && drive" :key="keyOf(preview.entry)" :drive="drive" :entry="preview.entry" :poster="thumbs[preview.entry.path]" :audio="preview.kind === 'audio'" @failure="streamFailed" />
          <img v-else-if="!preview.url && thumbs[preview.entry.path]" class="preview-image" :src="thumbs[preview.entry.path]" :alt="preview.entry.name" />
          <img v-else-if="preview.kind === 'image'" class="preview-image" :src="preview.url" :alt="preview.entry.name" />
          <video v-else-if="preview.kind === 'video'" class="preview-video" :src="preview.url" controls autoplay></video>
          <div v-else-if="preview.kind === 'audio'" class="preview-audio"><h3>{{ preview.entry.name }}</h3><audio :src="preview.url" controls autoplay></audio></div>
          <iframe v-else class="preview-pdf" :src="preview.url" :title="preview.entry.name"></iframe>
        </div>
      </section>
    </div>
  </section>
</template>
