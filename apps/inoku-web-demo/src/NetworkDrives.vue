<script setup lang="ts">
// Read-only browsing of the SMB drives linked to this household. The node is the SMB client, so
// this works from any network the browser can reach the node from. Linking, renaming and removing
// a drive is done in a native app; the node refuses a browser those requests.
import { computed, nextTick, onActivated, onBeforeUnmount, onDeactivated, onMounted, ref, watch } from "vue";
import { ArrowDownWideNarrow, ArrowUpNarrowWide, ChevronRight, Download, Grid2X2, HardDrive, LayoutList, Play, RefreshCw, SlidersHorizontal, X, Check, Ellipsis, ArrowLeft, ArrowRight, Copy, Info, Link2 } from "lucide-vue-next";
import { t, language } from "./i18n";
import FileDetailsDrawer from "./FileDetailsDrawer.vue";
import { browserImageBlob } from "./imagePreview";
import { fileBadge, fileIcon, fileKind, fileVisualClass, formatSize, unsupportedBrowserVideo, type Kind } from "./fileVisuals";
import { canShareNetworkFiles, canStreamNetworkMedia, browseNetwork, downloadNetworkEntry, driveSource, listNetworkDrives, modifiedAt, originalDate, networkStreamUrl, networkThumbnail, networkFileMime, readNetworkFile, warmNetworkPage, type NetworkDrive, type NetworkEntry, type TrackDownload } from "./networkDrives";
import { ZipTooLarge } from "./zipArchive";
import { startNodeDownload } from "./leitherRuntime";
import FileGridCard from "./FileGridCard.vue";
import FilePagination from "./FilePagination.vue";
import NetworkMediaPlayer from "./NetworkMediaPlayer.vue";
import VideoLoadingSpinner from "./VideoLoadingSpinner.vue";
import MediaDownloadProgress from "./MediaDownloadProgress.vue";
import ZoomableImage from "./ZoomableImage.vue";
import { imageDisplayUrl } from "./mediaDownload";

const props = defineProps<{ track: TrackDownload }>();
const emit = defineEmits<{ notify: [message: string]; copy: [drive: NetworkDrive, entries: NetworkEntry[]]; share: [drive:NetworkDrive, entry:NetworkEntry] }>();
const drives = ref<NetworkDrive[]>([]);
const drivesLoading = ref(true), drivesError = ref("");
const drive = ref<NetworkDrive | null>(null);
const path = ref("/");
const entries = ref<NetworkEntry[]>([]);
const loading = ref(false), error = ref("");
const thumbs = ref<Record<string, string>>({});
const viewMode = ref<"grid" | "list">("grid");
// Opens by name, A to Z, as Files and the phones do.
const sortBy = ref("Name"), ascending = ref(true);
const page = ref(1), pageSize = ref(50);
const preview = ref<{ entry: NetworkEntry; kind: Kind; url: string; failure: string; streaming: boolean; videoWaiting?: boolean; progress?: number | null } | null>(null);
const busy = ref("");
// The download in progress, so its status line can offer Cancel. A folder is zipped here a file at a time.
const downloadTask = ref<AbortController | null>(null);
const selecting=ref(false),selectedPaths=ref(new Set<string>()),menuPath=ref<string|null>(null),details=ref<NetworkEntry|null>(null),batchBusy=ref(false);
const selectedEntries=computed(()=>sorted.value.filter(entry=>selectedPaths.value.has(entry.path)));
const pageSelected=computed(()=>paged.value.length>0&&paged.value.every(entry=>selectedPaths.value.has(entry.path)));
function clearSelection(){selecting.value=false;selectedPaths.value=new Set();menuPath.value=null}
function toggleSelection(entry:NetworkEntry){if(batchBusy.value)return;const next=new Set(selectedPaths.value);next.has(entry.path)?next.delete(entry.path):next.add(entry.path);selectedPaths.value=next}
function selectPage(){const next=new Set(selectedPaths.value);for(const entry of paged.value)pageSelected.value?next.delete(entry.path):next.add(entry.path);selectedPaths.value=next}
let entryClickTimer:number|undefined;
function clickEntry(entry:NetworkEntry){
  // While selecting, a file still opens; its tick box, here or in the preview, selects it.
  if(selecting.value&&entry.folder){toggleSelection(entry);return}
  if(entryClickTimer)clearTimeout(entryClickTimer);
  entryClickTimer=window.setTimeout(()=>{entryClickTimer=undefined;activate(entry)},220);
}
function doubleClickEntry(entry:NetworkEntry){
  if(entryClickTimer){clearTimeout(entryClickTimer);entryClickTimer=undefined}
  if(!selecting.value||!entry.folder)activate(entry);
}
function activate(entry:NetworkEntry){if(batchBusy.value)return;if(selecting.value&&entry.folder)toggleSelection(entry);else void open(entry)}
function copyNetworkSelection(chosen:NetworkEntry[]=selectedEntries.value){
  if(!drive.value||!chosen.length)return;
  emit("copy",{...drive.value},chosen.map(entry=>({...entry})));menuPath.value=null;
}
// One item streams from the node when it can, and the browser shows the progress; true when it did.
// Several are still saved one after another by this page: each stream starts as a navigation, and
// starting the next would cancel one whose reply has not arrived yet.
async function downloadEntry(current:NetworkDrive,entry:NetworkEntry,stream=false):Promise<boolean>{
  busy.value=t("Downloading {0} · {1}%",entry.name,0);
  const task=new AbortController(),signal=task.signal;
  downloadTask.value=task;
  try{
    const streamed=stream?await networkStreamUrl(current,entry,signal):null;
    signal.throwIfAborted();
    if(streamed){
      startNodeDownload(streamed.url,streamed.name);
      // The bytes never reach this page; the node reports how far they have got.
      if(streamed.id)props.track({name:streamed.name,size:entry.folder?0:entry.size,folder:entry.folder,id:streamed.id});
      return true;
    }
    const row=props.track({name:entry.name,size:entry.folder?0:entry.size,folder:entry.folder,cancel:()=>task.abort()});
    try{await downloadNetworkEntry(driveSource(current),entry,message=>{busy.value=message},signal,row.progress);row.end("complete")}
    catch(failure){row.end(wasCancelled(failure)?"cancelled":"failed");throw failure}
    return false;
  }finally{if(downloadTask.value===task)downloadTask.value=null}
}
// A cancelled download is not a failure to explain; the error names no cause worth showing.
const wasCancelled=(failure:unknown)=>failure instanceof DOMException&&failure.name==="AbortError";
async function downloadSelected(){
  if(batchBusy.value||busy.value||!drive.value)return;
  const chosen=[...selectedEntries.value],current=drive.value;if(!chosen.length)return;
  batchBusy.value=true;let completed=0;
  try{for(const entry of chosen){try{await downloadEntry(current,entry);completed++}catch(failure){if(wasCancelled(failure)){emit("notify",t("Download cancelled."));return}emit("notify",failure instanceof ZipTooLarge?t("This folder is too large for one ZIP file. Download its subfolders separately."):t((failure as Error).message))}}emit("notify",t("{0} of {1} downloads started.",completed,chosen.length))}
  finally{busy.value="";batchBusy.value=false}
}
let run = 0, previewRun = 0, previewAbort: AbortController | undefined;

const kindOf = (entry: NetworkEntry): Kind => entry.folder ? "folder" : fileKind(entry.name);
const segments = computed(() => {
  let walked = "";
  return path.value.split("/").filter(Boolean).map(name => ({ name, path: walked += "/" + name }));
});
// Folders first, then the chosen key in the chosen direction, with the name breaking ties.
const sorted = computed(() => {
  const key = sortBy.value;
  const direction = ascending.value ? 1 : -1;
  const compare = (a: NetworkEntry, b: NetworkEntry) => key === "Size" ? a.size - b.size
    : key === "Type" ? kindOf(a).localeCompare(kindOf(b))
    : key === "Name" ? 0 : key === "Original date" ? originalDate(a) - originalDate(b) : modifiedAt(a) - modifiedAt(b);
  return [...entries.value].sort((a, b) => {
    if (a.folder !== b.folder) return a.folder ? -1 : 1;
    return (compare(a, b) || a.name.localeCompare(b.name, language.value, { numeric: true })) * direction;
  });
});
const previewEntries=computed(()=>sorted.value.filter(entry=>!entry.folder));
function navigatePreview(direction:number){
  const listing=previewEntries.value,index=listing.findIndex(entry=>entry.path===preview.value?.entry.path);
  if(index<0||listing.length<2)return;
  void open(listing[(index+direction+listing.length)%listing.length]!);
}
function previewKeydown(event:KeyboardEvent){
  if(!preview.value&&selectedEntries.value.length&&(event.metaKey||event.ctrlKey)&&event.key.toLowerCase()==="c"&&!(event.target as HTMLElement)?.closest?.("input,textarea,select,[contenteditable=true]")&&!window.getSelection()?.toString()){event.preventDefault();copyNetworkSelection();return}

  if(!preview.value)return;
  if(event.key==="Escape"){event.preventDefault();closePreview()}
  else if(event.key==="ArrowLeft"||event.key==="ArrowRight"){event.preventDefault();navigatePreview(event.key==="ArrowLeft"?-1:1)}
}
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
  clearSelection();menuPath.value=null;details.value=null;entries.value=[];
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
// Covers for the page on screen, asked together in display order and named as
// one page, so the node makes exactly this page first and drops the previous
// page's unfinished covers. Pending covers re-ask at the node's pace, so they
// appear one by one as they finish instead of one late batch. The page after
// this one warms behind it, ready by the time the reader turns.
let thumbnailRun = 0;
async function loadThumbnails(mine: number) {
  const current = drive.value;
  if (!current) return;
  const attempt = ++thumbnailRun;
  const pageID = `${path.value}|${sortBy.value}|${ascending.value}|${pageSize.value}|${page.value}`;
  void warmNetworkPage(current, sorted.value.slice(page.value * pageSize.value, (page.value + 1) * pageSize.value));
  for (let round = 0; round < 30; round++) {
    if (mine !== run || attempt !== thumbnailRun) return;
    const wanted = paged.value.filter(entry => !entry.folder && ["image", "video"].includes(kindOf(entry)) && !thumbs.value[entry.path] && entry.size > 0);
    if (wanted.length === 0) return;
    const answers = await Promise.all(wanted.map(entry => networkThumbnail(current, entry, pageID)
      .then(cover => ({ entry, cover }), () => ({ entry, cover: undefined }))));
    if (mine !== run || attempt !== thumbnailRun) return;
    let waiting = 0, retryAfter = 1;
    for (const { entry, cover } of answers) {
      if (cover?.status === "ready") thumbs.value = { ...thumbs.value, [entry.path]: kept.get(keyOf(entry))?.url ?? cover.url };
      else if (cover?.status === "pending") { waiting++; retryAfter = Math.max(retryAfter, Math.min(300, cover.retryAfter)); }
    }
    if (waiting === 0) return;
    await new Promise(resolve => setTimeout(resolve, retryAfter * 1000));
  }
}
function openDrive(next: NetworkDrive) { drive.value = next; path.value = "/"; thumbs.value = {}; void loadFolder(); }
function navigate(next: string) { path.value = next; void loadFolder(); }
watch([pageSize,sortBy,ascending],()=>{page.value=1});
watch([page, pageSize, sortBy, ascending], () => { void loadThumbnails(run); });
// Covers are generated in display order from the top of the page, so a new
// page starts where they start: the browser keeps the scroll position without
// this, and the reader lands mid-page while the node works above the fold.
const browserHeading = ref<HTMLElement | null>(null);
async function changePage(next: number) {
  page.value = next;
  await nextTick();
  browserHeading.value?.scrollIntoView({ block: "start" });
  browserHeading.value?.focus({ preventScroll: true });
}
function changePageSize(size: number) { pageSize.value = size; void changePage(1); }

const mimeOf=networkFileMime;
// Other previewable formats use a bounded whole-file preview. MP4 playback reads ranges.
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
    for(const [path,url] of Object.entries(thumbs.value))if(url===value.url)delete thumbs.value[path];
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

  closePreview();
  // As in Files, reject unsupported containers before fetching an entire video.
  if (unsupportedBrowserVideo(entry.name)) {
    preview.value = { entry, kind, streaming: false, videoWaiting: false, url: "", failure: t("This browser cannot play this media format. Download it instead.") };
    return;
  }
  const abort = previewAbort = new AbortController(), mine = previewRun, key = keyOf(entry);
  // The ref hands back a reactive proxy, never the object stored in it, so a run counter, not
  // object identity, says whether this preview is still the one on screen.
  const current = () => mine === previewRun && preview.value ? preview.value : null;
  const streaming = !wholeFile && (kind === "video" || kind === "audio") && canStreamNetworkMedia(entry.name);
  const held = kept.get(key);
  if (held) { kept.delete(key); kept.set(key, held); }
  preview.value = { entry, kind, streaming, videoWaiting: kind === "video", url: held?.url ?? "", failure: !streaming && entry.size > previewLimit(kind) ? t("This file is too large to open in the browser. Download it instead.") : "" };
  // Keep the cover visible, with byte progress followed by a rendering indicator.
  if (streaming || held || preview.value.failure || !["image","video","audio","pdf"].includes(kind)) return;
  try {
    preview.value.progress = 0;
    const original = await readNetworkFile(driveSource(drive.value!), entry, (received,total)=>{
      const shown=current();if(shown)shown.progress=total>0?Math.min(1,received/total):null;
    }, abort.signal);
    if(current())current()!.progress=1;
    if(!current())return;
    const blob = kind === "image" ? await browserImageBlob(original,entry.name) : original;
    const url = kind === "image" ? await imageDisplayUrl(blob, abort.signal) : URL.createObjectURL(blob.slice(0, blob.size, mimeOf(entry.name)));
    const shown = current();
    if (!shown) { URL.revokeObjectURL(url); return; }
    if(keep(key, blob, url)&&kind==="image")thumbs.value={...thumbs.value,[entry.path]:url};
    shown.url = url;
  } catch (failure) { const shown = current(); if (shown && !abort.signal.aborted) shown.failure = t((failure as Error).message); }
  finally { const shown=current();if(shown)delete shown.progress; }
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
  if (busy.value||batchBusy.value||!drive.value) return;
  const current=drive.value;
  try { const streamed=await downloadEntry(current,entry,true);emit("notify",t(streamed?"{0} is downloading. Your browser shows its progress.":"Saved {0}",entry.name)); }
  catch (failure) { emit("notify",wasCancelled(failure)?t("Download cancelled."):failure instanceof ZipTooLarge?t("This folder is too large for one ZIP file. Download its subfolders separately."):t((failure as Error).message)); }
  finally { busy.value = ""; }
}
function dismissOutsideMenu(event: Event) {
  if (!(event.target instanceof Element) || !event.target.closest(".item-action-menu,.card-menu,.row-more")) menuPath.value=null;
}
// App.vue keeps this view alive while another view is shown, so the open drive and folder are
// still there on return. Its page listeners and an open preview belong only to the shown view.
onMounted(()=>{void loadDrives()});
onActivated(()=>{window.addEventListener("keydown",previewKeydown);document.addEventListener("click",dismissOutsideMenu,true)});
onDeactivated(()=>{document.removeEventListener("click",dismissOutsideMenu,true);window.removeEventListener("keydown",previewKeydown);menuPath.value=null;details.value=null;closePreview()});
onBeforeUnmount(() => { if(entryClickTimer)clearTimeout(entryClickTimer);run++; closePreview(); forgetKept(); });
</script>

<template>
  <section class="page inner-page" @click="menuPath=null" @keydown.esc="menuPath=null">
    <div class="page-title-row">
      <div class="network-page-heading">
        <h1>{{ drive ? drive.name : t("Network drives") }}</h1>
        <span class="network-read-only">{{ t("Read only") }}</span>
      </div>
    </div>
    <div v-if="busy" class="toast-message" role="status">{{ busy }} <button v-if="downloadTask" class="toast-cancel" :aria-label="t('Cancel')" :title="t('Cancel')" @click="downloadTask.abort()"><X :size="18" aria-hidden="true"/></button></div>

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
      <div ref="browserHeading" class="browser-heading compact-browser-heading" tabindex="-1">
        <div class="breadcrumbs">
          <button class="network-crumb" :title="drive.name" :aria-current="segments.length?undefined:'page'" :disabled="batchBusy||!!busy" @click="navigate('/')">{{ drive.name }}</button>
          <template v-for="(segment,index) in segments" :key="segment.path">
            <ChevronRight :size="16" />
            <button class="network-crumb" :title="segment.name" :aria-current="index===segments.length-1?'page':undefined" :disabled="batchBusy||!!busy" @click="navigate(segment.path)">{{ segment.name }}</button>
          </template>
        </div>
        <div class="browser-tools">
          <button class="icon-button" :disabled="loading||batchBusy||!!busy" :aria-label="t('Refresh this folder')" :title="t('Refresh')" @click="loadFolder"><RefreshCw :size="16" :class="{ 'preview-spinner': loading }" /></button>
          <button class="select-mode-button" :disabled="loading||batchBusy||!!busy" :class="{active:selecting}" @click="selecting?clearSelection():selecting=true">{{selecting?t("Cancel"):t("Select")}}</button>
          <label class="sort-control"><SlidersHorizontal :size="16" />
            <select v-model="sortBy" :aria-label="t('Sort files')">
              <option value="Recently modified">{{ t("Modified date") }}</option><option value="Original date">{{ t("Date") }}</option><option value="Name">{{ t("Name") }}</option>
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
      <div v-if="selecting" class="selection-toolbar"><strong>{{t("{0} selected",selectedEntries.length)}}</strong><button class="text-button" :disabled="batchBusy" @click="selectPage">{{pageSelected?t("Deselect page"):t("Select page")}}</button><span></span><button :disabled="!selectedEntries.length||batchBusy||!!busy" @click="downloadSelected"><Download :size="16"/>{{batchBusy?t("Downloading…"):t("Download")}}</button><button :disabled="!selectedEntries.length||batchBusy" @click="copyNetworkSelection()"><Copy :size="16"/>{{t("Copy to")}}</button></div>
      <p v-if="error" class="capacity-error" role="alert">{{ error }}</p>
      <FilePagination v-if="entries.length > 25" :page="page" :page-size="pageSize" :total="entries.length" @page="changePage" @page-size="changePageSize" />
      <div v-if="loading && !entries.length" class="empty-state roomy-empty" role="status"><RefreshCw :size="25" class="preview-spinner" /><p>{{ t("Loading this folder…") }}</p></div>
      <div v-else-if="!entries.length && !error" class="empty-state"><h3>{{ t("This folder is empty") }}</h3></div>
      <div v-else-if="viewMode === 'grid'" class="file-grid">
        <FileGridCard v-for="entry in paged" :key="entry.path"
          :name="entry.name" :kind="kindOf(entry)" :thumbnail="thumbs[entry.path]"
          :detail="`${entry.folder ? t('Folder') : formatSize(entry.size)} · ${dateOf(entry)}`"
          :selecting="selecting" :selected="selectedPaths.has(entry.path)" :selection-disabled="batchBusy"
          @click="clickEntry(entry)" @dblclick.stop="doubleClickEntry(entry)" @keydown.enter="activate(entry)"
          @contextmenu.prevent.stop="!selecting&&!batchBusy&&(menuPath=entry.path)"
          @select="toggleSelection(entry)" @menu="menuPath=menuPath===entry.path?null:entry.path">
              <template #menu><div v-if="!selecting&&menuPath===entry.path" class="item-action-menu card-action-menu" role="menu" @dblclick.stop @click.stop="menuPath=null"><button :disabled="batchBusy||!!busy" @click="download(entry)"><Download :size="16"/>{{t("Download")}}</button><button @click="copyNetworkSelection([entry])"><Copy :size="16"/>{{t("Copy to")}}</button><button :disabled="!canShareNetworkFiles()" @click="drive&&emit('share',drive,entry)"><Link2 :size="16"/>{{t("Share")}}</button><button @click="details=entry"><Info :size="16"/>{{t("Details")}}</button></div></template>
            </FileGridCard>
      </div>
      <div v-else class="file-list">
        <div class="file-list-head"><span>{{ t("Name") }}</span><span>{{ t("Modified") }}</span><span>{{ t("Size") }}</span><span></span></div>
        <div v-for="entry in paged" :key="entry.path" class="file-row file-row-functional" :class="{selected:selectedPaths.has(entry.path)}" @contextmenu.prevent.stop="!selecting&&!batchBusy&&(menuPath=entry.path)">
          <button class="row-main-button" :aria-pressed="selecting?selectedPaths.has(entry.path):undefined" @click="clickEntry(entry)" @dblclick.stop="doubleClickEntry(entry)">
            <span class="row-name"><span v-if="selecting" class="selection-check inline" :class="{checked:selectedPaths.has(entry.path)}" @click.stop="toggleSelection(entry)" @dblclick.stop><Check v-if="selectedPaths.has(entry.path)" :size="13"/></span>
              <span class="row-icon" :class="fileVisualClass(entry.name, kindOf(entry))" :data-file-badge="fileBadge(entry.name, kindOf(entry))">
                <img v-if="thumbs[entry.path]" class="row-thumbnail" :src="thumbs[entry.path]" :alt="entry.name" />
                <component :is="fileIcon(entry.name, kindOf(entry))" v-else :size="28" />
              </span>
              <strong>{{ entry.name }}</strong>
            </span>
            <span>{{ dateOf(entry) }}</span><span>{{ entry.folder ? t("Folder") : formatSize(entry.size) }}</span><span class="row-status"></span>
          </button>
          <button v-if="!selecting" class="icon-button row-more" :aria-label="t('More actions for {0}',entry.name)" @click.stop="menuPath=menuPath===entry.path?null:entry.path"><Ellipsis :size="18"/></button>
          <div v-if="!selecting&&menuPath===entry.path" class="item-action-menu" role="menu" @dblclick.stop @click.stop="menuPath=null"><button :disabled="batchBusy||!!busy" @click="download(entry)"><Download :size="16"/>{{t("Download")}}</button><button @click="copyNetworkSelection([entry])"><Copy :size="16"/>{{t("Copy to")}}</button><button :disabled="!canShareNetworkFiles()" @click="drive&&emit('share',drive,entry)"><Link2 :size="16"/>{{t("Share")}}</button><button @click="details=entry"><Info :size="16"/>{{t("Details")}}</button></div>
        </div>
      </div>
      <FilePagination v-if="entries.length > 25" :page="page" :page-size="pageSize" :total="entries.length" @page="changePage" @page-size="changePageSize" />
    </template>

    <FileDetailsDrawer v-if="details&&drive&&!preview" :name="details.name" :kind="kindOf(details)" :thumbnail="thumbs[details.path]"
      :size="details.folder?undefined:formatSize(details.size)" :modified="dateOf(details)"
      :location="drive.name+details.path.slice(0,details.path.lastIndexOf('/'))" @close="details=null"/>

    <div v-if="preview" class="modal-backdrop preview-backdrop" @click.self="closePreview">
      <section class="preview-modal" role="dialog" aria-modal="true" :aria-label="t('Preview {0}', preview.entry.name)">
        <header class="preview-header">
          <div><small>{{ formatSize(preview.entry.size) }}</small><h2>{{ preview.entry.name }}</h2></div>
          <div class="preview-header-actions">
            <button v-if="selecting" class="preview-action" role="checkbox" :aria-checked="selectedPaths.has(preview.entry.path)" :aria-label="t('Select')" @click="toggleSelection(preview.entry)"><span class="selection-check inline" :class="{checked:selectedPaths.has(preview.entry.path)}"><Check v-if="selectedPaths.has(preview.entry.path)" :size="13"/></span>{{ t("Select") }}</button>
            <button class="preview-action" :disabled="!!busy" @click="download(preview.entry)"><Download :size="18" />{{ t("Download") }}</button>
            <button class="preview-close" :aria-label="t('Close preview')" @click="closePreview"><X :size="23" /></button>
          </div>
        </header>
        <div class="preview-stage">
          <div v-if="preview.failure" class="preview-placeholder"><h3>{{ preview.entry.name }}</h3><p>{{ preview.failure }}</p></div>
          <NetworkMediaPlayer v-else-if="preview.streaming && drive" :key="keyOf(preview.entry)" :drive="drive" :entry="preview.entry" :poster="thumbs[preview.entry.path]" :audio="preview.kind === 'audio'" @failure="streamFailed" />
          <ZoomableImage v-else-if="!preview.url && thumbs[preview.entry.path]" class="preview-image" :src="thumbs[preview.entry.path]" :alt="preview.entry.name" />
          <div v-else-if="!preview.url&&!preview.streaming&&['image','video','audio','pdf'].includes(preview.kind)" class="preview-placeholder"></div>
          <ZoomableImage v-else-if="preview.kind === 'image'" class="preview-image" :src="preview.url" :alt="preview.entry.name" />
          <video v-else-if="preview.kind === 'video'" :key="keyOf(preview.entry)" class="preview-video" :src="preview.url" controls autoplay playsinline
            @waiting="preview.videoWaiting=true" @canplay="preview.videoWaiting=false" @playing="preview.videoWaiting=false"
            @error="preview.videoWaiting=false;preview.failure=t('This video could not be loaded from LifeDrive.')"></video>
          <div v-else-if="preview.kind === 'audio'" class="preview-audio"><h3>{{ preview.entry.name }}</h3><audio :src="preview.url" controls autoplay></audio></div>
          <iframe v-else-if="preview.kind==='pdf'" class="preview-pdf" :src="preview.url" :title="preview.entry.name"></iframe>
          <div v-else class="preview-placeholder"><component :is="fileIcon(preview.entry.name,preview.kind)" :size="84"/><h3>{{preview.entry.name}}</h3><p>{{t("This file type does not have a browser preview. You can download it to open it in another app.")}}</p><button class="preview-download" :disabled="!!busy||batchBusy" @click="download(preview.entry)"><Download :size="18"/>{{t("Download file")}}</button></div>
          <VideoLoadingSpinner v-if="!preview.streaming && preview.kind==='video' && preview.videoWaiting && !preview.url && !preview.failure"/>
          <MediaDownloadProgress v-if="preview.kind!=='video' && preview.progress !== undefined" :value="preview.progress"/>
          <button v-if="previewEntries.length>1" class="preview-nav preview-previous" :aria-label="t('Previous file')" @click="navigatePreview(-1)"><ArrowLeft :size="24"/></button>
          <button v-if="previewEntries.length>1" class="preview-nav preview-next" :aria-label="t('Next file')" @click="navigatePreview(1)"><ArrowRight :size="24"/></button>
        </div>
        <footer class="preview-footer"><span>{{t("{0} of {1} in {2}",previewEntries.findIndex(entry=>entry.path===preview?.entry.path)+1,previewEntries.length,path==='/'?drive?.name:path)}}</span><span>{{t("← → to browse · Esc to close")}}</span></footer>
      </section>
    </div>
  </section>
</template>

<style scoped>
.network-page-heading { display: flex; align-items: baseline; flex-wrap: wrap; gap: 8px; }
.network-read-only { font-size: 12px; font-weight: 400; color: var(--muted); white-space: nowrap; }
</style>
