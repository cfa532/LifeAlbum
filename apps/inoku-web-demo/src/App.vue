<script setup lang="ts">
import { originalDate, modifiedDate } from "./fileDates";
import { t, language, languageOptions, setLanguage } from "./i18n";
import { computed, defineAsyncComponent, h, markRaw, nextTick, onBeforeUnmount, onMounted, provide, ref, shallowReactive, watch } from "vue";
import {
  ArchiveRestore, ArrowDownWideNarrow, ArrowLeft, ArrowRight, ArrowUpFromLine, ArrowUpNarrowWide, Camera, Check, ChevronDown, ChevronRight,
  Clock3, Copy, Download, Ellipsis, File as FileIcon, FileArchive, FileAudio, FileCode2, FileImage,
  FileSpreadsheet, FileText, FileType2, FileVideo, Files, Folder, FolderOpen, Grid2X2, Info, LayoutList, Link2,
  HardDrive, Layers, ListChecks, Menu, MoreHorizontal, Move, Pause, Play, Plus, RefreshCw, Search, Settings, Share2,
  Presentation, ShieldCheck, SlidersHorizontal, Trash2, Upload, Wifi, X,
} from "lucide-vue-next";
import { savedThumbnail, keepThumbnail } from "./thumbnailStorage";
import { awaitCovers } from "./thumbnails";
import { deleteFileBlob, getFileBlob, LIFEDRIVE_APP_ID, loadDriveState, putFileBlob, saveDriveState } from "./driveStorage";
import { forgetHousehold, isNodeId, isPublicShareGateway, linkedNodeId, needsPlainHTTP, nodeHTTPSDownloadOrigin, nodeUrl, shareDownloadOrigin, shareUploadPage, startNodeDownload, startSharedDownload, useShareNode } from "./leitherRuntime";
import { browserImageBlob, needsImageConversion } from "./imagePreview";
import { CancelledUpload, confirmUploadCancellation, type UploadCancellationTicket, type UploadCancellationResult, fetchNodeFile, copyBackupToFiles, copyOnLeither, createShareOnLeither, driveDownloadUrl, fileContentUrl, uploadOverLink, signalLinkBatch, openShare as resolveShareToken, openShareOnNode, shareContentUrl, createFolderOnLeither, getLeitherHealth, getNodeName, getOwnerProfile, getStorageSettings, LEITHER_NODE_URL, listLeitherObjects, searchLeither, listLeitherTrash, listSharesOnLeither, moveOnLeither, pinSharedFile, purgeOnLeither, readFromLeither, restoreOnLeither, revokeShareOnLeither, setOwnerProfile, setStorageMax, trashOnLeither, fileThumbnail, type RemoteObject, type ShareRecordRemote, type StorageArea, type StorageSettings, uploadProfileAvatar, uploadToLeither, randomId, listPendingDeliveries, acceptPendingDelivery, rejectPendingDelivery, type PendingDelivery } from "./leitherClient";
import { beginBrowserPairing, finishBrowserPairing, forgetHouseholdDevice, householdBinding, householdCall, loadHousehold, HouseholdSessionEnded, householdGeneration, householdScope, ContentChanged, startNodeConnection, type HouseholdBinding } from "./householdClient";
import { finishOpenTrace, hideOpenTrace, traceStep } from "./openTrace";
import { defaultBrowserName } from "./browserName";
import { checkNode, nodeConnection, NodeTransportError, stopNodeConnection } from "./nodeConnection";
import type { DownloadRow, NetworkDrive, NetworkEntry, TrackDownload } from "./networkDrives";
import FileGridCard from "./FileGridCard.vue";
import FilePagination from "./FilePagination.vue";
import { imageDisplayUrl, type DownloadProgress } from "./mediaDownload";
import VideoLoadingSpinner from "./VideoLoadingSpinner.vue";
import MediaDownloadProgress from "./MediaDownloadProgress.vue";
import { ZipBuilder, ZipTooLarge } from "./zipArchive";
import { fileBadge, fileIcon, fileKind, fileVisual, fileVisualClass, formatSize, unsupportedBrowserVideo, type Kind } from "./fileVisuals";
import brandIcon from "./assets/ledrive-icon.png?inline";

// Views, the modal block and the shared-drive page are fetched the first time they are shown, so
// the first page carries only the shell and the Files view. A fetch that fails (offline, node
// busy) leaves a message and tries again the next time the view opens, instead of a blank page.
// Chunks have fixed names and load from the app's latest version, so a page opened before
// LifeDrive was republished still runs its old lifedrive.js, and the new chunk it fetches imports
// names that build does not export. That fails as a SyntaxError and only a reload loads a matching
// set, so the page says so (appUpdated) instead of blaming the connection.
const appUpdated=ref(false);
const lazyFailed={render:()=>appUpdated.value?null:h("p",{class:"capacity-error",role:"alert"},t("This part of LifeDrive could not be loaded. Check your connection and try again."))};
const lazy=(loader:()=>Promise<unknown>)=>defineAsyncComponent({loader:(()=>loader().catch(error=>{if(error instanceof SyntaxError)appUpdated.value=true;throw error})) as never,errorComponent:lazyFailed,delay:0});
const SharedFolder=lazy(()=>import("./SharedFolder.vue"));
const SharedImage=lazy(()=>import("./SharedImage.vue"));
const LiveNetworkShare=lazy(()=>import("./LiveNetworkShare.vue"));
const NetworkDrives=lazy(()=>import("./NetworkDrives.vue"));
const SearchView=lazy(()=>import("./views/SearchView.vue"));
const TransfersView=lazy(()=>import("./views/TransfersView.vue"));
const SyncedView=lazy(()=>import("./views/SyncedView.vue"));
const SharingView=lazy(()=>import("./views/SharingView.vue"));
const TrashView=lazy(()=>import("./views/TrashView.vue"));
const SettingsView=lazy(()=>import("./views/SettingsView.vue"));
const Modals=lazy(()=>import("./views/Modals.vue"));
type View = "files" | "search" | "synced" | "network" | "transfers" | "sharing" | "trash" | "settings";
type Modal = "folder" | "upload" | "rename" | "move" | "batchMove" | "copyTo" | "share" | "requestFiles" | "shareAccess" | "backupPreview" | "update" | "help" | "profile" | "info" | "preview" | null;
type Item = { id:string; name:string; kind:Kind; parentId:string|null; sizeBytes:number; size:string; modified:string; modifiedAt:number; originalAt?:number; detail:string; accent:string; protected:boolean; trashedAt?:number|null; originalParentId?:string|null; blobId?:string; mimeType?:string; remoteId?:string; trashPath?:string; demo?:boolean };
type CopiedEntry = {source:"files";item:Item}|{source:"backups";object:RemoteObject}|{source:"network";drive:NetworkDrive;entry:NetworkEntry};
const fileClipboard=ref<{scope:string;generation:string;entries:CopiedEntry[]}|null>(null),clipboardBusy=ref(false);
const canPaste=computed(()=>Boolean(fileClipboard.value?.entries.length&&fileClipboard.value.scope===householdScope()&&fileClipboard.value.generation===householdGeneration()));
const filesContextMenu=ref<{x:number;y:number}|null>(null);
type Transfer = { id:string; name:string; detail:string; progress:number; status:"active"|"paused"|"failed"|"complete"|"cancelling"; kind:Kind; itemId?:string; saving?:boolean; cancellation?:UploadCancellationTicket; download?:boolean; downloadId?:string; speed?:string };
type ShareRecord = { token:string; itemId:string; createdAt:number; expiresAt:number; maxDownloads:number; downloads:number; password?:string };
type UserProfile = { mid:string; displayName:string; bio:string; avatarDataUrl:string; updatedAt:number };
type State = { contentScope?:string; contentGeneration?:string; recovered?:Item[]; version:number; items:Item[]; transfers:Transfer[]; shares?:ShareRecord[]; profiles?:Record<string,UserProfile> };
type UploadCandidate = { file:File; parentPath:string; parentId:string|null };
type DroppedFile = { file:File; relativePath:string };
type UpdateManifest = { product:string; version:string; releasedAt:string; command:string };

const stamp = Date.now();
const demoMode=import.meta.env.VITE_INOKU_DEMO==="true";
const seedItems:Item[] = [
  {id:"family",name:"Family photos",kind:"folder",parentId:null,sizeBytes:0,size:t("{0} item{1}",1,""),modified:t("Today"),modifiedAt:stamp-1e3,detail:t("Photographs gathered from family devices."),accent:"folder-family",protected:true,demo:true},
  {id:"letters",name:"Letters & documents",kind:"folder",parentId:null,sizeBytes:0,size:t("Empty folder"),modified:t("Yesterday"),modifiedAt:stamp-864e5,detail:t("Scanned letters and certificates."),accent:"folder-letters",protected:true,demo:true},
  {id:"hangzhou",name:"1998 — Summer in Hangzhou.jpg",kind:"image",parentId:null,sizeBytes:4800000,size:"4.8 MB",modified:t("Today"),modifiedAt:stamp-2e3,detail:t("Scanned from a family album."),accent:"memory-lake",protected:true,demo:true},
  {id:"voice",name:"Dad's voice — Sunday lunch.m4a",kind:"audio",parentId:null,sizeBytes:18200000,size:"18.2 MB",modified:new Date(stamp-3456e5).toLocaleDateString(language.value,{month:"short",day:"numeric"}),modifiedAt:stamp-3456e5,detail:t("12 min 48 sec · Recorded on iPhone"),accent:"memory-audio",protected:true,demo:true},
  {id:"videos",name:"Home videos",kind:"folder",parentId:null,sizeBytes:0,size:t("Empty folder"),modified:new Date(stamp-5184e5).toLocaleDateString(language.value,{month:"short",day:"numeric"}),modifiedAt:stamp-5184e5,detail:t("Birthdays, holidays, and ordinary days."),accent:"folder-videos",protected:true,demo:true},
  {id:"travel",name:"Travel documents.pdf",kind:"pdf",parentId:null,sizeBytes:2100000,size:"2.1 MB",modified:new Date(stamp-864e6).toLocaleDateString(language.value,{month:"short",day:"numeric"}),modifiedAt:stamp-864e6,detail:t("Saved locally · Protection pending"),accent:"memory-document",protected:false,demo:true},
  {id:"picnic",name:"Family picnic — West Lake.jpg",kind:"image",parentId:"family",sizeBytes:3200000,size:"3.2 MB",modified:new Date(stamp-1728e5).toLocaleDateString(language.value,{month:"short",day:"numeric"}),modifiedAt:stamp-1728e5,detail:t("Inside Family photos"),accent:"memory-garden",protected:true,demo:true},
];
const seedTransfers:Transfer[] = [];
const saved = loadDriveState<State>();
const legacyDemoItems=new Set(["recipe","notes"]),legacyDemoTransfers=new Set(["t1","t2","t3","t4"]);
const initialItems=(saved?.items??seedItems).filter(item=>!legacyDemoItems.has(item.id));
const initialTransfers=(saved?.transfers??seedTransfers).filter(transfer=>!legacyDemoTransfers.has(transfer.id)).map(transfer=>(transfer.status==="active"||transfer.status==="paused")&&!transfer.downloadId?{...transfer,status:"failed" as const,detail:t("Interrupted before completion")}:transfer);
let cacheScope=saved?.contentScope??"",cacheGeneration=saved?.contentGeneration??"0";
const recovered=ref<Item[]>(saved?.recovered??[]);
const items=ref(initialItems), transfers=ref(initialTransfers), shares=ref(saved?.shares??[]), profiles=ref(saved?.profiles??{});
const connectionState=computed(()=>demoMode?"local":nodeConnection.value==="online"?"connected":nodeConnection.value==="offline"?"offline":"connecting"), remoteObjects=ref<Record<string,RemoteObject>>({});
// The browser opens LifeDrive only after the phone approves it. This is that
// pairing, in the terms the UI shows.
type OwnerSession={uid:string;deviceLabel:string;publicUsername:string};
const ownerSession=ref<OwnerSession|null>(demoMode?{uid:"demo-owner",deviceLabel:t("Demo browser"),publicUsername:"local-owner"}:null),authState=ref<"checking"|"required"|"authenticated">(demoMode?"authenticated":"checking");
const authBusy=ref(false),authError=ref(""),pairingStored=ref(false);
// The pairing the phone approved, with the rights it carries on this node.
const pairedBinding=ref<HouseholdBinding|null>(null);
// Files an anonymous sender delivered over an upload link, which nobody has
// agreed to yet. See docs/LIFEDRIVE_PENDING_DELIVERIES.md.
const pendingDeliveries=ref<PendingDelivery[]>([]),pendingBusy=ref("");
// Request files: an upload link, a password-protected way for someone with no
// LifeDrive account to send files into one folder.
const requestFileSizeLimitMb = 20 * 1024;
const requestDefaultMaxUploads = 10;
const requestMaxMb=ref(100), requestMaxUploads=ref(requestDefaultMaxUploads), requestPassword=ref(""), requestBusy=ref(false), requestAutoApprove=ref(true);
// My devices, as the phone shows it: this user's devices, requests waiting for
// approval, and for an administrator the people on this node.
type DeviceRow={id:string;label:string;platform:string;state:string;last_seen?:number;manage_devices?:boolean;added_at?:number;revoked_at?:number;expires_at?:number;sync_root?:string};
type PendingDevice={request_id:string;label:string;verification_code:string};
type MemberRow={user_id:string;display_name:string;state:string;administrator?:boolean};
const devices=ref<DeviceRow[]>([]),pendingDevices=ref<PendingDevice[]>([]),members=ref<MemberRow[]>([]),devicesLoading=ref(false),deviceBusy=ref(false),devicesError=ref("");
let devicesRun=0;
// Synced: the backups this user's devices wrote, grouped by app as the phone
// groups them, and their own trash.
type SyncedArchive={path:string;deviceRoot:string;legacy:boolean;size:number;modifiedAt:string};
const SYNC_DIRECTORIES:[string,string][]=[["Photos",t("Photos")],["Files",t("iOS Files")]];
const syncedTab=ref<"apps"|"trash">("apps"),syncedFolders=ref<RemoteObject[]>([]),backupTrash=ref<RemoteObject[]>([]),syncedLoading=ref(false),syncedError=ref(""),syncedBusy=ref(false);
const syncedRoot=ref(""),syncedPath=ref(""),syncedTitle=ref(""),syncedObjects=ref<RemoteObject[]>([]),syncedListing=ref(false);
// Covers for backup files, by path, drawn the way Files draws its own.
const syncedThumbs=ref<Record<string,string>>({});
const trashThumbs=ref<Record<string,string>>({}),trashThumbSources=new Map<string,string>();
// Moves to Trash the node has not answered yet. Such a row has no trash path, so Restore and
// Delete forever on it wait for the answer.
const trashInFlight=ref(new Set<string>());
const backupPreview=ref<RemoteObject|null>(null),backupPreviewUrl=ref("");
const syncedSortBy=ref("Recently modified"),syncedSortAscending=ref(false),syncedPage=ref(1),syncedPageSize=ref(50);
const backupPreviewItems=computed(()=>{
  const key=syncedSortBy.value,direction=syncedSortAscending.value?1:-1;
  return [...syncedObjects.value].filter(object=>object.kind!=="folder").sort((a,b)=>{
  const value=key==="Name"?a.display_name.localeCompare(b.display_name):key==="Size"?Number(a.plaintext_size||0)-Number(b.plaintext_size||0):key==="Type"?remoteMediaKind(a).localeCompare(remoteMediaKind(b)):(key==="Original date"?originalDate(a)-originalDate(b):modifiedDate(a)-modifiedDate(b));
  return (value||a.display_name.localeCompare(b.display_name))*direction;
});});
// The selection lives here, like the page and sort, so the backup preview can tick files too.
const syncedSelecting=ref(false),syncedSelected=ref(new Set<string>());
function toggleSyncedSelected(key:string){const next=new Set(syncedSelected.value);next.has(key)?next.delete(key):next.add(key);syncedSelected.value=next}
function navigateBackupPreview(direction:number){
  const listing=backupPreviewItems.value,index=listing.findIndex(object=>object.path===backupPreview.value?.path);
  if(index<0||listing.length<2)return;
  void openBackupObject(listing[(index+direction+listing.length)%listing.length]!,direction);
}
let syncedRun=0,syncedPageRun=0;
// Sharing: links this user published, and a file someone else shared that can
// be kept on this node.
const sharedLinks=ref<ShareRecordRemote[]>([]),sharesLoading=ref(false);
const receiveLiveUrl=ref("");
const receivedLinkText=ref(""),receivedFile=ref<{name:string;cid:string}|null>(null),receivePassword=ref(""),receiveNeedsPassword=ref(false),receiveBusy=ref(false),receiveError=ref(""),receiveSaveName=ref(""),receivePinned=ref(false);
// Searching inside text files, as the phone does, reading them from the drive.
const searchContents=ref(false),contentMatches=ref<Set<string>>(new Set()),contentSearching=ref(false);
let contentSearchRun=0;
// Pairing this browser: it draws a code the phone scans and approves, then
// polls until that approval arrives. See householdClient.ts.
const pairLabel=ref(defaultBrowserName()),pairCanvas=ref<HTMLCanvasElement|null>(null),pairCodeReady=ref(false),pairStatus=ref("");
const showPairNodeInput=window.location.hostname==="drive.lepan.org"||window.location.hostname==="drive.lepan.org.cn";
const pairNodeId=ref(linkedNodeId());
let pairingRun=0,pairPollTimer:number|undefined;
const ownerMid=ref("");
const storageSettings=ref<StorageSettings|null>(null),storageLimitGb=ref(""),storageBusy=ref(false),storageSaving=ref(false),storageError=ref(""),storageRestartRequired=ref(false);
const profile=ref<UserProfile|null>(demoMode&&ownerSession.value?profiles.value[ownerSession.value.uid]??null:null),profileSaving=ref(false),profileSavePending=ref(false),profileSaveError=ref("");

const activeView=ref<View>("files"), networkVisit=ref(0), folderId=ref<string|null>(null), viewMode=ref<"grid"|"list">("grid"), trashViewMode=ref<"grid"|"list">("grid"), sortBy=ref("Name"), sortAscending=ref(true);
const requestedFilePage=ref(1), filePageSize=ref(50), filesHeading=ref<HTMLElement|null>(null);
const folderLoading=ref(false), folderLoadError=ref(""), searchLoading=ref(false), folderChoicesLoading=ref(false);
let folderListingRun=0, searchListingRun=0, folderChoicesRun=0, trashListingRun=0;
const query=ref(""), kindFilter=ref<"all"|Kind>("all"), protectionFilter=ref("all"), filtersOpen=ref(false), selected=ref<Item|null>(null);
const menuId=ref<string|null>(null), transferMenuId=ref<string|null>(null), addMenu=ref(false), modal=ref<Modal>(null), modalItemId=ref<string|null>(null);
const selectionMode=ref(false), selectedIds=ref<Set<string>>(new Set());
const folderName=ref(""), editName=ref(""), destination=ref("root"), pendingFiles=ref<File[]>([]), uploadRunning=ref(false), shareLink=ref(""), toast=ref(""), mobileMenu=ref(false);
const shareExpiresAt=ref(""), shareExpiryDays=ref("7"), shareMaxDownloads=ref("10"), sharePasswordEnabled=ref(false), sharePassword=ref(""), shareCreatedToken=ref(""), shareCopied=ref(false);
const shareCreating=ref(false);
const shareItems=ref<Item[]>([]);
const shareAccessError=ref(""), shareAccessBlocked=ref(false), activeShareToken=ref("");
const sharePasswordPrompt=ref(false), sharePasswordEntry=ref(""), sharePasswordBusy=ref(false);
// Visitor side of an upload link: the password unlocked it, so it is kept for
// the transfer calls, which each re-present it.
const linkUploadPassword=ref("");
// One row per file the sender picked, so a batch reports itself: what is waiting,
// what is in flight, what landed and under which name, and what failed and why.
// A single progress bar and a single error string could only ever show the last.
// markRaw keeps the File out of Vue's reactivity: a proxied File throws when
// slice() is called on it during chunking. Carrying it on the row removes the
// parallel array the list used to need, so removing a row cannot desynchronise
// rows from files.
type LinkUpload={file:File;name:string;dir?:string;size:number;status:"ready"|"sending"|"failed";progress:number;detail:string;controller?:AbortController;saving?:boolean;transferId?:string};
const linkUploads=ref<LinkUpload[]>([]), linkUploadBusy=ref(false), linkUploadPaused=ref(false);
const linkUploadDialog=ref<HTMLDialogElement|null>(null);
const linkUploadResult=ref<{sent:number;failed:number;staged:boolean}|null>(null);
type LinkBatch={id:string;sent:number;staged:boolean;heartbeat?:number};
let linkBatch:LinkBatch|null=null;
const linkDropActive=ref(false), linkDropReading=ref(false);
const directUploadPage=ref("");
// A share link is a visitor surface, not a way into the drive. This flag selects
// the share-only view, so the owner's app shell is never rendered behind it.
const shareVisit=ref(isShareRequest());
const directMediaLoading=ref(true);
const sharedDownloadBusy=ref(false);
const sharedVisitor=ref<{name:string;kind:string;url:string;expiresAt:string;viewersUsed:number;maxViewers:number;maxBytes:number;source?:string}|null>(null);
const canChooseLinkFiles=computed(()=>sharedVisitor.value?.kind==="upload"&&!directUploadPage.value&&!linkUploadBusy.value&&!linkDropReading.value&&!linkUploadResult.value);
// A shared video, picture or recording opens as the file itself, filling the
// page. It is not a navigation to the file's URL because Chrome downloads a
// QuickTime file it is sent to, though a media element plays it.
const sharedDirect=computed(()=>{
  const visitor=sharedVisitor.value;
  if(!visitor||visitor.source==="network"||visitor.kind!=="file"||unsupportedBrowserVideo(visitor.name))return null;
  const kind=fileKind(visitor.name);
  return kind==="video"||kind==="image"||kind==="audio"?kind:null;
});
const installedServerVersion=ref(""), installedManifest=ref<UpdateManifest|null>(null), updateManifest=ref<UpdateManifest|null>(null);
const profileDisplayName=ref(""), profileBio=ref(""), profileAvatarDataUrl=ref(""), profileAvatarFile=ref<File|null>(null), profileAvatarError=ref(""), profileCropSource=ref("");
const profileFileInput=ref<HTMLInputElement|null>(null);
const driveDropActive=ref(false);let driveDragDepth=0;
const fileInput=ref<HTMLInputElement|null>(null), linkUploadInput=ref<HTMLInputElement|null>(null), linkFolderInput=ref<HTMLInputElement|null>(null), searchInput=ref<HTMLInputElement|null>(null), thumbnailUrls=ref<Record<string,string>>({}), thumbnailSources:Record<string,string>={},previewUrl=ref(""), previewText=ref<string|null>(null), previewLoading=ref(false), previewError=ref(""), videoLoading=ref(false); let toastTimer:number|undefined, itemClickTimer:number|undefined, thumbnailRun=0;
const previewRun=ref(0);
const mediaPreparing=ref(false),mediaProgress=ref<number|null>(null);
let previewRead:AbortController|undefined;

const nav=computed(()=>[
  {id:"files" as View,label:t("Files"),icon:Files},{id:"synced" as View,label:t("Synced devices"),icon:Layers},{id:"network" as View,label:t("Network drives"),icon:HardDrive},
  {id:"transfers" as View,label:t("Transfers"),icon:ArrowUpFromLine,badge:transfers.value.filter(t=>t.status==="active").length||undefined},
  // Files sent over request links wait on the Sharing page.
  {id:"sharing" as View,label:t("Sharing"),icon:Share2,badge:pendingDeliveries.value.length||undefined},
  {id:"trash" as View,label:t("Trash"),icon:Trash2},{id:"settings" as View,label:t("Settings"),icon:Settings},
]);
const currentFolder=computed(()=>folderId.value?items.value.find(i=>i.id===folderId.value)??null:null);
const crumbs=computed(()=>{const out:Item[]=[];let cur=currentFolder.value;while(cur){out.unshift(cur);cur=cur.parentId?items.value.find(i=>i.id===cur?.parentId)??null:null}return out});
// One direction for every key, as the phone apps sort: ascending comparison
// per key with a name tiebreak, flipped whole by the toolbar's arrow toggle.
// Files opens by name, A to Z, like the phones; the Trash page has no sort control
// of its own and stays newest first, as the phones' trash opens.
function sorted(values:Item[],key=sortBy.value,ascending=sortAscending.value){
  // Track the selected key and direction even if sorting does not call the comparator.
  const direction=ascending?1:-1;
  const compare=(a:Item,b:Item)=>key==="Name"?a.name.localeCompare(b.name):key==="Size"?(a.sizeBytes-b.sizeBytes||a.name.localeCompare(b.name)):key==="Type"?(a.kind.localeCompare(b.kind)||a.name.localeCompare(b.name)):((key==="Original date"?(a.originalAt??a.modifiedAt)-(b.originalAt??b.modifiedAt):a.modifiedAt-b.modifiedAt)||a.name.localeCompare(b.name));
  return [...values].sort((a,b)=>compare(a,b)*direction);
}
const folderItems=computed(()=>sorted(items.value.filter(i=>!i.trashedAt&&i.parentId===folderId.value)));
// Keep the full folder for counts and batch actions; only render the current page.
const filePageCount=computed(()=>Math.max(1,Math.ceil(folderItems.value.length/filePageSize.value)));
const filePage=computed(()=>Math.min(requestedFilePage.value,filePageCount.value));
const pagedFolderItems=computed(()=>folderItems.value.slice((filePage.value-1)*filePageSize.value,filePage.value*filePageSize.value));
const pageSelected=computed(()=>pagedFolderItems.value.length>0&&pagedFolderItems.value.every(item=>selectedIds.value.has(item.id)));
const selectedItems=computed(()=>folderItems.value.filter(item=>selectedIds.value.has(item.id)));
const folderSelected=computed(()=>folderItems.value.length>0&&selectedItems.value.length===folderItems.value.length);
const indexedSearch=ref<{query:string;ids:Set<string>}|null>(null);
const searchItems=computed(()=>{const q=query.value.trim().toLowerCase();return sorted(items.value.filter(i=>!i.trashedAt&&(!indexedSearch.value||indexedSearch.value.query!==q||searchContents.value||!i.remoteId||indexedSearch.value.ids.has(i.remoteId))&&(kindFilter.value==="all"||i.kind===kindFilter.value)&&(protectionFilter.value==="all"||(protectionFilter.value==="protected")===i.protected)&&(!q||i.name.toLowerCase().includes(q)||i.detail.toLowerCase().includes(q)||contentMatches.value.has(i.id))))});
const trashItems=computed(()=>sorted(items.value.filter(i=>i.trashedAt&&!items.value.find(p=>p.id===i.parentId)?.trashedAt),"Recently modified",false));
const thumbnailItems=computed(()=>activeView.value==="files"?pagedFolderItems.value:activeView.value==="search"?searchItems.value:[]);
const networkShareItem=ref<{drive:NetworkDrive;entry:NetworkEntry}|null>(null);
const modalItem=computed(()=>items.value.find(i=>i.id===modalItemId.value)??null);
const previewItems=computed(()=>{
  const listing=activeView.value==="search"&&searchItems.value.some(item=>item.id===modalItemId.value)
    ?searchItems.value:sorted(items.value.filter(item=>!item.trashedAt&&item.parentId===(modalItem.value?.parentId??null)));
  return listing.filter(item=>item.kind!=="folder");
});
const usedBytes=computed(()=>items.value.filter(i=>!i.trashedAt&&i.kind!=="folder").reduce((n,i)=>n+i.sizeBytes,0));
const serverUsedBytes=computed(()=>storageSettings.value?.usage_available?Number(storageSettings.value.used_bytes)||0:usedBytes.value);
const storageUsagePercent=computed(()=>storageSettings.value?.storage_max_bytes?Math.min(100,(serverUsedBytes.value/storageSettings.value.storage_max_bytes)*100):0);
// The sidebar bar is this drive's files against the node's storage limit. It used to divide by a
// fixed 10 MB per percent, so it read full at 1 GB whatever the limit was. Without a known limit
// (not an administrator, or not loaded yet) there is nothing to measure against, so it stays empty.
const activeTransfers=computed(()=>transfers.value.filter(t=>t.status==="active"||t.status==="paused"||t.status==="cancelling")), failedTransfers=computed(()=>transfers.value.filter(t=>t.status==="failed")), completeTransfers=computed(()=>transfers.value.filter(t=>t.status==="complete"));
// The node this browser is bound to. Not LEITHER_NODE_URL: that is the origin
// the page was served from, which for the shared client is the machine hosting
// it rather than anybody's drive. useNode resolves the real one at pairing.
const nodeId=ref("");
const nodeName=ref("");
const storageStatusLabel=computed(()=>connectionState.value==="connected"?t("Stored on LifeDrive"):t("Saved locally"));
// The paired node reports its locally installed release; a shared web app can
// synchronize ahead of that node's native service and installer files.
const currentVersionLabel=computed(()=>installedServerVersion.value||installedManifest.value?.version||"");
const updateAvailable=computed(()=>newerRelease(updateManifest.value?.version,currentVersionLabel.value));
const createdShare=computed(()=>shares.value.find(share=>share.token===shareCreatedToken.value)??null);
// Failed rows count as pending: otherwise a failure emptied the queue, the send
// button disappeared, and the sender was dropped back to "Choose files" with no
// way to retry the file they had already picked.
// Keep the active file visible even after a long run of individual failures.
const visibleLinkUploads=computed(()=>[
  ...linkUploads.value.filter(row=>row.status!=="failed"),
  ...linkUploads.value.filter(row=>row.status==="failed"),
].slice(0,100));
const linkUploadWaiting=computed(()=>linkUploads.value.filter(row=>row.status==="ready").length), linkUploadFailed=computed(()=>linkUploads.value.filter(row=>row.status==="failed").length);
const linkUploadPending=computed(()=>linkUploads.value.filter(entry=>entry.status==="ready"||entry.status==="failed").length);
const linkUploadRetry=computed(()=>linkUploadPending.value>0&&(linkUploadPaused.value||!linkUploads.value.some(entry=>entry.status==="ready")));
const requestSettingsValid=computed(()=>Number.isInteger(requestMaxUploads.value)&&requestMaxUploads.value>0&&requestMaxUploads.value<=5000&&Number(requestMaxMb.value)>0&&Number(requestMaxMb.value)<=requestFileSizeLimitMb&&Date.parse(shareExpiresAt.value)>Date.now()&&requestPassword.value.length>=4&&requestPassword.value.length<=64);
// The share dialog takes days and downloads as typed text, as the iOS and Android
// composers do, and validates that text, so clearing or pasting never falls back
// to an earlier number. 0 days never expires and 0 downloads is no limit.
function wholeNumber(text:string){return /^\d+$/.test(text)?Number(text):null}
const shareExpiryValid=computed(()=>{const days=wholeNumber(shareExpiryDays.value);return days!==null&&Number.isFinite(new Date(Date.now()+days*24*60*60*1000).getTime())});
const shareMaxDownloadsValid=computed(()=>{const limit=wholeNumber(shareMaxDownloads.value);return limit!==null&&limit<=10000});
const shareSettingsValid=computed(()=>shareExpiryValid.value&&shareMaxDownloadsValid.value&&(!sharePasswordEnabled.value||(sharePassword.value.length>=4&&sharePassword.value.length<=64)));
// Where the shared item lives, shown under its name as the native composers do.
const shareItemLocation=computed(()=>{
  if(shareItems.value.length>1)return shareItems.value.map(item=>item.name).join(", ");
  const network=networkShareItem.value,path=network?network.entry.path:modalItem.value?itemPath(modalItem.value):"";
  const cut=path.lastIndexOf("/"),parent=cut>0?path.slice(0,cut).replace(/^\/+/,""):"",origin=network?t("Network drives"):t("Files");
  return parent?`${origin} / ${parent}`:origin;
});
// Copy and Share hand over the link with its password, as Android does.
const shareCreatedText=computed(()=>createdShare.value?.password?`${shareLink.value}\n${t("Password: {0}", createdShare.value.password)}`:shareLink.value);
const canSystemShare=typeof navigator.share==="function";
const activeProfile=computed(()=>profile.value??undefined);
const ownerDisplayName=computed(()=>activeProfile.value?.displayName.trim()||ownerSession.value?.publicUsername||ownerSession.value?.deviceLabel||t("LifeDrive owner"));
const ownerAvatarDataUrl=computed(()=>activeProfile.value?.avatarDataUrl||"");
const ownerInitials=computed(()=>ownerDisplayName.value.trim().split(/\s+/).map(part=>part[0]).join("").slice(0,2).toUpperCase()||t("LO"));
const profileDraftInitials=computed(()=>profileDisplayName.value.trim().split(/\s+/).map(part=>part[0]).join("").slice(0,2).toUpperCase()||ownerInitials.value);

saveDriveState({version:4,contentScope:cacheScope,contentGeneration:cacheGeneration,recovered:recovered.value,items:items.value,transfers:transfers.value,shares:shares.value,profiles:demoMode?profiles.value:{}});
watch([items,transfers,shares,profiles,recovered],()=>saveDriveState({version:4,contentScope:cacheScope,contentGeneration:cacheGeneration,recovered:recovered.value,items:items.value,transfers:transfers.value,shares:shares.value,profiles:demoMode?profiles.value:{}}),{deep:true});
watch([folderId,sortBy,sortAscending,filePageSize],()=>{requestedFilePage.value=1},{flush:"sync"});
watch(filePageCount,count=>{requestedFilePage.value=Math.min(requestedFilePage.value,count)});
watch(filePage,()=>{closeFloatingMenus();selected.value=null;if(itemClickTimer){clearTimeout(itemClickTimer);itemClickTimer=undefined}});
// Paging through photos in the full-screen preview moves the list underneath along with it: switch to
// the page that holds the photo and scroll it into view, so closing the preview leaves the list where
// the viewer stopped. Previews opened from search or Synced have no such list position.
watch(modalItemId,async id=>{
  if(!id||modal.value!=="preview"||activeView.value!=="files")return;
  const index=folderItems.value.findIndex(item=>item.id===id);
  if(index<0)return;
  const page=Math.floor(index/filePageSize.value)+1,pageChanged=page!==filePage.value;
  requestedFilePage.value=page;
  await nextTick();
  Array.from(document.querySelectorAll<HTMLElement>("[data-item-id]")).find(element=>element.dataset.itemId===id)?.scrollIntoView({block:pageChanged?"center":"nearest"});
});
watch(()=>thumbnailItems.value.map(item=>`${item.id}:${item.kind}:${item.remoteId??""}:${thumbnailSource(item)}`).join("|"),refreshThumbnails,{immediate:true});
watch(modal,(next,previous)=>{
  if(next!=="preview"&&next!=="backupPreview")videoLoading.value=false;
  if(previous!==next&&(previous==="preview"||previous==="backupPreview")){
    if(previous==="preview"&&next===null)selected.value=null;
    stopPreviewWork();
    if(previous==="preview")releasePreviewUrl();else releaseBackupPreviewUrl();
  }
},{flush:"sync"});
watch(authState,state=>{if(state!=="authenticated"){stopPreviewWork()}},{flush:"sync"});
watch(folderId,()=>clearSelection());
watch([query,searchContents,activeView],()=>void searchFileContents());
watch([query,searchContents],()=>{if(activeView.value==="search")void loadSearchListing()});
watch([activeView,folderId],([view],[previousView])=>{
  if(view==="search"&&view!==previousView)void loadSearchListing();
  if(view==="trash"&&view!==previousView)void loadTrashListing();
  if(view==="files")void syncFromLeither();
});
watch(modal,value=>{if(value==="move"||value==="batchMove"||value==="copyTo")void loadFolderChoices()});
function closeFloatingMenus(){filesContextMenu.value=null;menuId.value=null;transferMenuId.value=null;addMenu.value=false}
function clearSelection(){selectionMode.value=false;selectedIds.value=new Set()}
// Each view keeps where it was while another view is shown, like a native tab bar. Choosing the
// view that is already shown returns it to its top level: the Files home, the synced device list
// and the network drive list (a remount, since an open network drive has no other way back).
function go(view:View){const previous=activeView.value;activeView.value=view;if(view==="network"&&previous==="network")networkVisit.value++;selected.value=null;if(view!=="files")clearSelection();closeFloatingMenus();mobileMenu.value=false;if(view==="settings"){void loadStorageSettings();void loadDevices()}if(view==="synced"){if(previous==="synced")showSyncedApps();else if(!syncedPath.value){void loadSynced();void loadDevices()}}if(view==="sharing"){void loadShares();void loadPendingDeliveries()}}
function goHome(){clearSelection();requestedFilePage.value=1;folderId.value=null;go("files")}
function accent(kind:Kind){return kind==="folder"?"folder-new":kind==="image"?"memory-garden":kind==="audio"?"memory-audio":"memory-document"}
function notify(message:string,duration=3400){toast.value=message;if(toastTimer)clearTimeout(toastTimer);toastTimer=window.setTimeout(()=>toast.value="",duration)}
async function loadInstalledVersion(){
  try{
    const manifestUrl=LIFEDRIVE_APP_ID&&LEITHER_NODE_URL?`${LEITHER_NODE_URL}/mm/${encodeURIComponent(LIFEDRIVE_APP_ID)}:last/lifedrive-release.json`:"/lifedrive-release.json";
    const response=await fetch(manifestUrl,{cache:"no-store"});
    if(!response.ok)return;
    const release=await response.json() as Partial<UpdateManifest>;
    if(typeof release.product==="string"&&typeof release.version==="string"&&typeof release.releasedAt==="string"&&typeof release.command==="string")installedManifest.value=release as UpdateManifest;
  }catch{/* The local version stays unavailable if the published manifest cannot be read. */}
}
async function loadOfficialVersion(){
  updateManifest.value=null;
  try{
    const response=await fetch("https://registry.npmjs.org/@inoku%2Flepan/latest",{cache:"no-store"});
    if(!response.ok)return;
    const release=await response.json() as {version?:unknown};
    // npm publication is gated on activation of the matching shared app, so
    // latest is always installable. The command names latest rather than this
    // version: the installer has no downgrade guard, and a version copied from
    // a tab left open would install an older release over a newer one.
    if(typeof release.version==="string"&&/^\d+\.\d+\.\d+$/.test(release.version))updateManifest.value={product:"LifeDriveServerApp",version:release.version,releasedAt:"",command:"npx --yes @inoku/lepan@latest --upgrade"};
  }catch{/* The update notice stays hidden if npm cannot be checked. */}
}
function newerRelease(available:string|undefined,installed:string){
  if(!available||!/^\d+\.\d+\.\d+$/.test(available)||!/^\d+\.\d+\.\d+$/.test(installed))return false;
  const next=available.split(".").map(Number),current=installed.split(".").map(Number);
  for(let i=0;i<3;i++){if(next[i]!==current[i])return next[i]>current[i]}
  return false;
}
function reloadPage(){location.reload()}
async function copyUpdateCommand(){
  const command=updateManifest.value?.command;
  if(!command)return;
  try{await navigator.clipboard.writeText(command);notify(t("Upgrade command copied to clipboard."))}catch{notify(t("Select and copy the command manually."))}
}
function openFolder(item:Item){clearSelection();folderId.value=item.id;go("files")}
function showDetails(item:Item){selected.value=item;menuId.value=null}
function toggleSelection(item:Item){const next=new Set(selectedIds.value);next.has(item.id)?next.delete(item.id):next.add(item.id);selectedIds.value=next}
function beginSelection(){if(itemClickTimer){clearTimeout(itemClickTimer);itemClickTimer=undefined}selectionMode.value=true;selected.value=null;menuId.value=null}
function selectPage(){
  const next=new Set(selectedIds.value),deselect=pageSelected.value;
  for(const item of pagedFolderItems.value){
    if(deselect)next.delete(item.id);else next.add(item.id);
  }
  selectedIds.value=next;
}
// Selection already spans pages, so Select all covers every item in the folder, not just this page.
function selectFolder(){selectedIds.value=folderSelected.value?new Set():new Set(folderItems.value.map(item=>item.id))}
async function changeFilePage(page:number){
  requestedFilePage.value=Math.max(1,Math.min(page,filePageCount.value));
  await nextTick();
  filesHeading.value?.scrollIntoView({block:"start"});
  filesHeading.value?.focus({preventScroll:true});
}
function changeFilePageSize(size:number){filePageSize.value=size;void changeFilePage(1)}
// While selecting, a file still opens; its tick box, here or in the preview, selects it.
// A folder is ticked, since opening it would clear the selection.
function handleItemClick(item:Item){selectionMode.value&&item.kind==="folder"?toggleSelection(item):clickItem(item)}
function handleItemDoubleClick(item:Item){if(!selectionMode.value)doubleClickItem(item)}
function handleItemActivate(item:Item){selectionMode.value&&item.kind==="folder"?toggleSelection(item):activate(item)}
function clickItem(item:Item){
  if(itemClickTimer)clearTimeout(itemClickTimer);
  itemClickTimer=window.setTimeout(()=>{item.kind==="folder"?openFolder(item):openPreview(item);itemClickTimer=undefined},220);
}
function doubleClickItem(item:Item){
  if(itemClickTimer){clearTimeout(itemClickTimer);itemClickTimer=undefined}
  showDetails(item);
}
function activate(item:Item){item.kind==="folder"?openFolder(item):openPreview(item)}
function releasePreviewUrl(){if(previewUrl.value){releaseObjectUrl(previewUrl.value);previewUrl.value=""}previewText.value=null;previewError.value="";previewConvertible.value=false}
// Browsers cannot play these containers at all. The node converts a Files video to an MP4
// beside it, as the phones offer (apps/lifedrive-identity/video_convert.go).
const previewConvertible=ref(false);
function convertibleVideo(item:Item){return !item.demo&&!item.trashedAt&&!!item.remoteId&&/\.(wmv|avi|flv)$/i.test(item.name)}
function mp4Name(name:string){return name.replace(/\.[^.]*$/,"")+".mp4"}
// The page only places the order; the node converts whether or not it stays open, and the
// MP4 appears in the folder once the node has saved it. The node refuses an order it cannot
// carry out at once. Nobody watches a conversion, so one that fails later is kept by the node
// until a client shows it and the person dismisses it, as the phones do.
type ConversionFailure={id:string;name:string;error:string};
const conversionFailures=ref<ConversionFailure[]>([]),conversionRefusal=ref<ConversionFailure|null>(null);
const conversionReport=computed(()=>conversionRefusal.value??conversionFailures.value[0]??null);
async function convertToMp4(item:Item){
  const remote=item.remoteId?remoteObjects.value[item.remoteId]:undefined;if(!remote)return;
  const scope=householdScope(),generation=householdGeneration();
  modal.value=null;
  try{
    const begun=await householdCall<{job_id?:string}>("video.convert",{path:remote.path});
    if(!begun.job_id)throw new Error(t("The node refused this request."));
    if(householdScope()===scope&&householdGeneration()===generation)notify(t("The conversion will be executed on the server. {0} will appear in this folder when it is done.",mp4Name(item.name)),6500);
  }catch(error){
    // Offline, the connection row already says so.
    if(error instanceof NodeTransportError||householdScope()!==scope||householdGeneration()!==generation)return;
    conversionRefusal.value={id:"",name:item.name,error:error instanceof Error&&error.message?error.message:t("The request could not be completed.")};
  }
}
async function loadConversionFailures(){
  if(demoMode||authState.value!=="authenticated")return;
  try{conversionFailures.value=(await householdCall<{failures?:ConversionFailure[]}>("video.convert_failures")).failures??[]}catch{/* asked again on the next refresh */}
}
function dismissConversionReport(report:ConversionFailure){
  if(report===conversionRefusal.value){conversionRefusal.value=null;return}
  conversionFailures.value=conversionFailures.value.filter(failure=>failure.id!==report.id);
  // Not dismissed on the node (offline), it shows again with a later refresh.
  void householdCall("video.convert_dismiss",{id:report.id}).catch(()=>{});
}
function pageShown(){retryPendingCancellations();if(document.visibilityState==="visible")void loadConversionFailures()}
function releaseBackupPreviewUrl(){releaseObjectUrl(backupPreviewUrl.value);backupPreviewUrl.value=""}
function stopPreviewWork(){previewRun.value++;previewRead?.abort();previewRead=undefined;mediaPreparing.value=false;mediaProgress.value=null}
// Only display URLs are converted; downloads and synced originals keep their bytes.
const completedImages = new Map<string, Blob>();
let completedImageBytes = 0;
function clearCompletedImages(){completedImages.clear();completedImageBytes=0}
function rememberCompletedImage(object:RemoteObject,area:StorageArea,blob:Blob){
  const key=thumbnailKey(object,area),old=completedImages.get(key);
  if(old)completedImageBytes-=old.size;
  completedImages.delete(key);
  if(blob.size<=192*1024*1024){completedImages.set(key,blob);completedImageBytes+=blob.size}
  for(const [oldKey,value] of completedImages){
    if(completedImageBytes<=192*1024*1024&&completedImages.size<=64)break;
    completedImages.delete(oldKey);completedImageBytes-=value.size;
  }
  // Keep only a small derivative for cards, generated from the completed image.
  // Give this task its own URL so closing fullscreen cannot cancel it.
  const url=URL.createObjectURL(blob);
  void keepThumbnail(key,url).then(cover=>{
    if(!cover||key!==thumbnailKey(object,area))return;
    if(area==="backups"){
      releaseObjectUrl(syncedThumbs.value[object.path]??"");syncedThumbs.value[object.path]=URL.createObjectURL(cover);
    }else for(const item of items.value){
      const remote=item.remoteId?remoteObjects.value[item.remoteId]:undefined;
      if(!remote||thumbnailKey(remote,area)!==key)continue;
      releaseObjectUrl(thumbnailUrls.value[item.id]??"");thumbnailUrls.value[item.id]=URL.createObjectURL(cover);thumbnailSources[item.id]=thumbnailSource(item);
    }
  }).finally(()=>URL.revokeObjectURL(url));
}
async function displayContentUrl(object:RemoteObject,area:StorageArea="files",requireRanges=false,signal?:AbortSignal,progress?:DownloadProgress){
  if(remoteMediaKind(object)==="image"){
    const key=thumbnailKey(object,area),cached=completedImages.get(key);
    if(cached){completedImages.delete(key);completedImages.set(key,cached);progress?.(object.plaintext_size,object.plaintext_size);return URL.createObjectURL(cached)}
  }
  if(!progress&&!needsImageConversion(object.display_name,object.media_type))return fileContentUrl(object,area,requireRanges);
  const blob=await readFromLeither(object,area,signal,progress);
  signal?.throwIfAborted();
  const display=await browserImageBlob(blob,object.display_name);
  signal?.throwIfAborted();
  if(remoteMediaKind(object)==="image"){
    const url=await imageDisplayUrl(display,signal);
    rememberCompletedImage(object,area,display);
    return url;
  }
  return URL.createObjectURL(display);
}
function beginMediaPreparation(current:()=>boolean):DownloadProgress{
  mediaPreparing.value=true;mediaProgress.value=0;previewRead=new AbortController();
  return(received,total)=>{if(current())mediaProgress.value=total>0?Math.min(1,received/total):null};
}
function thumbnailKey(object:RemoteObject,area:StorageArea){
  return JSON.stringify([householdScope(),householdGeneration(),area,object.path,object.content_id||object.modified_at,object.plaintext_size]);
}
function isTextFile(item:Item){return Boolean(item.mimeType?.toLowerCase().startsWith("text/")||/\.(txt|md|markdown|json|csv|log|xml|yaml|yml)$/i.test(item.name))}
// What a cover was made from: the file's content ID, so a replaced file gets a
// new cover and an unchanged one keeps its own.
function thumbnailSource(item:Item){const remote=item.remoteId?remoteObjects.value[item.remoteId]:undefined;return remote?.content_id||remote?.path||""}
async function refreshThumbnails(){
  const run=++thumbnailRun;
  // Covers are kept between visits. Wiping them whenever the shown page changed
  // -- which includes leaving Files and coming back -- re-fetched every one.
  const present=new Set(items.value.filter(item=>!item.trashedAt).map(item=>item.id));
  for(const [id,url] of Object.entries(thumbnailUrls.value)){
    if(!present.has(id)){releaseObjectUrl(url);delete thumbnailUrls.value[id];delete thumbnailSources[id]}
  }
  const visible=thumbnailItems.value.filter(item=>["image","video"].includes(item.kind)&&!item.trashedAt&&item.remoteId&&remoteObjects.value[item.remoteId]&&
    !(thumbnailUrls.value[item.id]&&thumbnailSources[item.id]===thumbnailSource(item)));
  for(const item of visible)thumbnailSources[item.id]=thumbnailSource(item);
  const keys=new Map(visible.map(item=>[item.id,thumbnailKey(remoteObjects.value[item.remoteId!],"files")]));
  const restored=new Set<string>();
  for(const item of visible){
    const blob=await savedThumbnail(keys.get(item.id)!);
    if(run!==thumbnailRun)return;
    if(blob){releaseObjectUrl(thumbnailUrls.value[item.id]??"");thumbnailUrls.value[item.id]=URL.createObjectURL(blob);restored.add(item.id)}
  }
  // Restore saved covers before asking the node for missing ones. Photos and videos ask the
  // node first, together, as the phones do: one small reply per cover, made from the photo's
  // embedded preview where it has one (a RAW's too). The node answers "pending" while it
  // makes one; keep asking at the delay it names while this page of covers is shown.
  await awaitCovers(visible.filter(item=>!restored.has(item.id)),item=>fileThumbnail(remoteObjects.value[item.remoteId!]),(item,url)=>{
    if(completedImages.has(keys.get(item.id)!)){releaseObjectUrl(url);return}
    releaseObjectUrl(thumbnailUrls.value[item.id]??"");thumbnailUrls.value[item.id]=url;void keepThumbnail(keys.get(item.id)!,url)
  },()=>run===thumbnailRun);

}
function releaseObjectUrl(url:string){if(url.startsWith("blob:"))URL.revokeObjectURL(url)}
function mediaUnavailable(event:Event){
  const media=event.currentTarget as HTMLMediaElement;
  if(media.dataset.previewRun!==String(previewRun.value))return;
  videoLoading.value=false;
  if(modal.value==="preview")previewError.value=t("This video could not be played. Try again or download it to open in another app.");
  else notify(t("This video could not be loaded from LifeDrive."));
  void checkNode();
}
// A photo's or video's cover, to show the moment its preview opens.
function previewPoster(item:Item|null|undefined){return item&&["image","video"].includes(item.kind)?thumbnailUrls.value[item.id]??"":""}
async function openPreview(item:Item,direction=1){
  if(item.kind==="folder")return openFolder(item);
  selected.value=null;menuId.value=null;modalItemId.value=item.id;releasePreviewUrl();previewLoading.value=true;videoLoading.value=item.kind==="video";modal.value="preview";
  stopPreviewWork();
  const run=previewRun.value,current=()=>run===previewRun.value&&modal.value==="preview"&&modalItemId.value===item.id;
  if(unsupportedBrowserVideo(item.name,item.mimeType)){
    previewConvertible.value=convertibleVideo(item);previewLoading.value=false;videoLoading.value=false;
    previewError.value=previewConvertible.value
      ?t("{0} videos can't play here. Your node can convert this one to MP4 and save it as {1} in the same folder.",item.name.slice(item.name.lastIndexOf(".")+1).toUpperCase(),mp4Name(item.name))
      :t("This browser cannot play this media format. Download it instead.");
    return;
  }
  try{
    // Stream remote media so large videos can start and seek immediately.
    // If preparing that URL fails, a recent upload may still be stored locally.
    const remote=item.remoteId?remoteObjects.value[item.remoteId]:undefined;
    if(remote&&!isTextFile(item)){
      if(nodeConnection.value==="offline")void checkNode();
      try{
        const progress=item.kind==="image"?beginMediaPreparation(current):undefined;
        const url=await displayContentUrl(remote,"files",item.kind==="video",previewRead?.signal,progress);
        if(!current()){releaseObjectUrl(url);return}
        if(current()){previewUrl.value=url}else releaseObjectUrl(url)
      }catch(error){
        if(!current())return;
        const blob=item.blobId?await getFileBlob(item.blobId):null;
        if(!current())return;
        if(!blob)throw error;
        if(item.kind==="image"){mediaPreparing.value=true;mediaProgress.value=1}
        const display=await browserImageBlob(blob,item.name);
        const url=item.kind==="image"?await imageDisplayUrl(display):URL.createObjectURL(display);
        if(current())previewUrl.value=url;else releaseObjectUrl(url);
      }
    }else{
      const blob=await ensureItemBlob(item);
      if(!current())return;
      if(blob){
        if(isTextFile(item)){const text=await blob.text();if(current())previewText.value=text}
        else {
          if(item.kind==="image"){mediaPreparing.value=true;mediaProgress.value=1}
          const display=await browserImageBlob(blob,item.name);
          const url=item.kind==="image"?await imageDisplayUrl(display):URL.createObjectURL(display);
          if(current())previewUrl.value=url;else releaseObjectUrl(url);
        }
      }else if(!item.demo)throw new Error("preview.file_unavailable");
    }
  }catch{
    if(current())previewError.value=t("This file could not be opened from LifeDrive.");
  }finally{
    if(current()){
      previewLoading.value=false;mediaPreparing.value=false;
      if(!previewUrl.value||previewError.value)videoLoading.value=false;
    }
  }
}
function navigatePreview(direction:number){const current=modalItem.value;if(!current)return;const index=previewItems.value.findIndex(item=>item.id===current.id);if(index<0)return;const next=previewItems.value[(index+direction+previewItems.value.length)%previewItems.value.length];if(next)openPreview(next,direction)}
function previewDetails(){const item=modalItem.value;if(!item)return;selected.value?.id===item.id?selected.value=null:showDetails(item)}
function trashFromPreview(){const item=modalItem.value;if(!item)return;modal.value=null;trashItem(item)}
function openUpload(){addMenu.value=false;pendingFiles.value=[];modal.value="upload"}
function takeFiles(files:FileList|File[]){pendingFiles.value=Array.from(files)}
function chooseFiles(){fileInput.value?.click()}
function onFileInput(e:Event){const el=e.target as HTMLInputElement;if(el.files)takeFiles(el.files);el.value=""}
function onDrop(e:DragEvent){if(e.dataTransfer?.files.length)takeFiles(e.dataTransfer.files)}
function containsDraggedFiles(event:DragEvent){return Array.from(event.dataTransfer?.types??[]).includes("Files")}
function onDriveDragEnter(event:DragEvent){if(!containsDraggedFiles(event))return;driveDragDepth+=1;driveDropActive.value=true}
function onDriveDragOver(event:DragEvent){if(!containsDraggedFiles(event))return;if(event.dataTransfer)event.dataTransfer.dropEffect="copy";driveDropActive.value=true}
function onDriveDragLeave(){driveDragDepth=Math.max(0,driveDragDepth-1);if(!driveDragDepth)driveDropActive.value=false}
function readFileEntry(entry:FileSystemFileEntry){return new Promise<File>((resolve,reject)=>entry.file(resolve,reject))}
function readDirectoryBatch(reader:FileSystemDirectoryReader){return new Promise<FileSystemEntry[]>((resolve,reject)=>reader.readEntries(resolve,reject))}
async function walkDroppedEntry(entry:FileSystemEntry,prefix:string,files:DroppedFile[],directories:Set<string>){
  const relativePath=prefix?`${prefix}/${entry.name}`:entry.name;
  if(entry.isFile){files.push({file:await readFileEntry(entry as FileSystemFileEntry),relativePath});return}
  if(!entry.isDirectory)return;
  directories.add(relativePath);
  const reader=(entry as FileSystemDirectoryEntry).createReader();
  while(true){const batch=await readDirectoryBatch(reader);if(!batch.length)break;for(const child of batch)await walkDroppedEntry(child,relativePath,files,directories)}
}
async function collectDroppedFiles(dataTransfer:DataTransfer){
  const files:DroppedFile[]=[],directories=new Set<string>();
  // Capture every item before the first await. Some browsers expose a mix of
  // directory entries and plain files, and the drag data expires after drop.
  const items=Array.from(dataTransfer.items??[]).filter(item=>item.kind==="file");
  const sources=items.length
    ?items.map((item,index)=>item.webkitGetAsEntry?.()??item.getAsFile()??dataTransfer.files[index])
    :Array.from(dataTransfer.files);
  for(const source of sources){
    if(!source)throw new Error("Unreadable dropped item");
    if("isDirectory" in source){
      await walkDroppedEntry(source,"",files,directories);
      continue;
    }
    const file=source;
    const relativePath=file.webkitRelativePath||file.name;
    files.push({file,relativePath});
    for(let parent=relativeParent(relativePath);parent;parent=relativeParent(parent))directories.add(parent);
  }
  return{files,directories:[...directories]};
}
function joinRemotePath(parent:string,relative:string){const clean=relative.split("/").filter(Boolean).join("/");return clean?`${parent==="/"?"":parent}/${clean}`:parent}
function relativeParent(path:string){const index=path.lastIndexOf("/");return index<0?"":path.slice(0,index)}
function updateTransfer(id:string,changes:Partial<Transfer>){const transfer=transfers.value.find(item=>item.id===id);if(transfer)Object.assign(transfer,changes)}
function remoteKind(value:string):Kind{return ["folder","image","audio","video","pdf","file"].includes(value)?value as Kind:"file"}
function remoteMediaKind(object:RemoteObject):Kind{
  if(object.kind==="folder")return"folder";
  const inferred=fileKind(object.display_name,object.media_type);
  return inferred!=="file"?inferred:remoteKind(object.kind);
}
// Leither's file listing carries no times, so the node sends modified_at null.
// Unknown stays 0: stamping "now" gave every file a new time on every listing,
// which reshuffled "Recently modified" and restarted every cover.
function remoteDate(value:string|null){const time=value?Date.parse(value):NaN;return Number.isFinite(time)?time:0}
function folderPath(item:Item|null){
  if(!item)return"/";if(item.remoteId?.startsWith("/"))return item.remoteId;
  const names:string[]=[];let current:Item|null=item;
  while(current){names.unshift(current.name);current=current.parentId?items.value.find(candidate=>candidate.id===current?.parentId)??null:null}
  return`/${names.join("/")}`;
}
function itemPath(item:Item){if(item.remoteId?.startsWith("/"))return item.remoteId;const parent=item.parentId?items.value.find(candidate=>candidate.id===item.parentId)??null:null;return`${folderPath(parent)==="/"?"":folderPath(parent)}/${item.name}`}
function replaceRemotePrefix(sourcePath:string,destinationPath:string){
  for(const item of items.value){if(item.remoteId===sourcePath||item.remoteId?.startsWith(sourcePath+"/"))item.remoteId=destinationPath+item.remoteId.slice(sourcePath.length)}
  const next:Record<string,RemoteObject>={};for(const [path,object] of Object.entries(remoteObjects.value)){const updated=path===sourcePath||path.startsWith(sourcePath+"/")?destinationPath+path.slice(sourcePath.length):path;next[updated]={...object,object_id:updated,path:updated}}remoteObjects.value=next;
}
function remoteItem(remote:RemoteObject,trashed=false,known?:Map<string,Item>):Item{
  const kind=remoteMediaKind(remote),parent=remote.parent_id==="root"?null:known?known.get(remote.parent_id):items.value.find(item=>item.id===remote.parent_id||item.remoteId===remote.parent_id);
  const modifiedAt=modifiedDate(remote);
  return {id:remote.object_id,name:remote.display_name,kind,parentId:parent?.id??(remote.parent_id==="root"||remote.parent_id==="/"?null:remote.parent_id),sizeBytes:Number(remote.plaintext_size)||0,size:kind==="folder"?t("Folder"):formatSize(Number(remote.plaintext_size)||0),modified:trashed?t("Deleted from LifeDrive"):modifiedAt?new Date(modifiedAt).toLocaleDateString(language.value,{month:"short",day:"numeric"}):"—",modifiedAt,originalAt:originalDate(remote)||undefined,detail:t("Stored on LifeDrive · Direct Leither File path"),accent:accent(kind),protected:true,mimeType:remote.media_type,remoteId:remote.original_path||remote.object_id,trashPath:remote.trash_path,trashedAt:trashed?modifiedAt:null};
}
async function ensureItemBlob(item:Item):Promise<Blob|null>{
  if(item.blobId){const cached=await getFileBlob(item.blobId);if(cached)return cached}
  if(isShareRequest())return null;
  const remote=item.remoteId?remoteObjects.value[item.remoteId]:undefined;if(!remote)return null;
  try{const blob=await readFromLeither(remote),blobId=`remote_${randomId()}`;await putFileBlob(blobId,blob);item.blobId=blobId;return blob}catch{return null}
}
function remoteParentPath(path:string){return path.slice(0,path.lastIndexOf("/"))||"/"}
function listingSnapshot(){return new Map(items.value.map(item=>[item.id,{...item}]))}
function mergeRemoteListing(remote:RemoteObject[],path:string,recursive=false,foldersOnly=false,complete=true,snapshot?:Map<string,Item>){
  // A response started before a local edit must not undo that edit.
  const changed=new Set(items.value.filter(item=>{
    if(!snapshot)return false;
    const before=snapshot.get(item.id);
    return !before||(Object.keys(item) as (keyof Item)[]).some(key=>item[key]!==before[key]);
  }).map(item=>item.id));
  const currentIds=new Set(items.value.map(item=>item.id));
  const blockedPaths=new Set<string>();
  for(const before of snapshot?.values()??[]){
    if(before.remoteId&&(changed.has(before.id)||!currentIds.has(before.id)))blockedPaths.add(before.remoteId);
  }
  function blocked(path:string){
    while(path!=="/"){if(blockedPaths.has(path))return true;path=remoteParentPath(path)}
    return false;
  }
  const editedAncestors=new Set<string>();
  for(const item of items.value){
    if(!changed.has(item.id))continue;
    let ancestor=item.remoteId??itemPath(item);
    while(ancestor!=="/"){editedAncestors.add(ancestor);ancestor=remoteParentPath(ancestor)}
  }
  // Replace only the requested scope. Other visited folders and their ancestors
  // remain cached so breadcrumbs, previews, and local operations keep working.
  const returned=new Set(remote.map(object=>object.object_id));
  const missing=new Set(items.value.filter(item=>item.remoteId&&!item.trashedAt&&!changed.has(item.id)&&!blocked(item.remoteId)&&!editedAncestors.has(item.remoteId)&&
    (!foldersOnly||item.kind==="folder")&&(recursive||remoteParentPath(item.remoteId)===path)&&
    !returned.has(item.remoteId)).map(item=>item.remoteId!));
  if(complete&&missing.size){
    const removed=new Set<string>();
    items.value=items.value.filter(item=>{
      if(item.trashedAt||changed.has(item.id))return true;
      let candidate=item.remoteId??"";
      while(candidate&&candidate!=="/"){
        if(missing.has(candidate)){removed.add(item.id);return false}
        candidate=remoteParentPath(candidate);
      }
      return true;
    });
    selectedIds.value=new Set([...selectedIds.value].filter(id=>!removed.has(id)));
    if(selected.value&&removed.has(selected.value.id))selected.value=null;
  }
  const known=new Map<string,Item>();
  for(const item of items.value){
    if(item.trashedAt)continue;
    known.set(item.id,item);known.set(item.remoteId??itemPath(item),item);
  }
  const additions:Item[]=[];
  for(const object of [...remote].sort((a,b)=>a.path.split("/").length-b.path.split("/").length)){
    if(blocked(object.path))continue;
    const local=known.get(object.object_id)??known.get(object.path);
    if(local&&changed.has(local.id))continue;
    const mapped=remoteItem(object,false,known);
    const item=local??mapped;
    // A time this page knows (an upload or rename made here) outlives a listing
    // that has none to offer.
    if(local)Object.assign(local,mapped,{id:local.id,blobId:local.blobId,trashedAt:null,originalParentId:undefined,trashPath:undefined},
      mapped.modifiedAt?{}:{modifiedAt:local.modifiedAt,modified:local.modified});
    else additions.push(item);
    known.set(object.object_id,item);known.set(object.path,item);known.set(item.id,item);
    remoteObjects.value[object.object_id]=object;
  }
  items.value.push(...additions);
  const retained=new Set(items.value.filter(item=>!item.trashedAt).map(item=>item.remoteId));
  for(const id of Object.keys(remoteObjects.value))if(!retained.has(id))delete remoteObjects.value[id];
}
async function syncFromLeither(){
  if(demoMode||authState.value!=="authenticated")return;
  const run=++folderListingRun,parentId=folderId.value,path=folderPath(currentFolder.value),snapshot=listingSnapshot();
  folderLoading.value=true;folderLoadError.value="";
  try{
    const listing=await listLeitherObjects(path);
    if(run!==folderListingRun||folderId.value!==parentId||folderPath(currentFolder.value)!==path||authState.value!=="authenticated")return;
    // Also filter responses from older nodes that ignore the shallow-list flag.
    const direct=listing.objects.filter(object=>remoteParentPath(object.path)===path);
    mergeRemoteListing(direct,path,false,false,!listing.truncated,snapshot);

    if(listing.truncated)notify(t("This folder listing is incomplete because the node’s listing limit was reached."),6500);
  }catch{
    if(run!==folderListingRun||folderId.value!==parentId||folderPath(currentFolder.value)!==path||authState.value!=="authenticated")return;

    folderLoadError.value=t("Could not refresh this folder. Showing any saved items.");
    notify(folderLoadError.value);
    if(!householdBinding()){ownerSession.value=null;pairingStored.value=false;authState.value="required"}
  }finally{if(run===folderListingRun)folderLoading.value=false}
}
async function loadSearchListing(){
  if(demoMode||authState.value!=="authenticated")return;
  const run=++searchListingRun,snapshot=listingSnapshot(),q=query.value.trim(),indexed=!!q&&!searchContents.value;searchLoading.value=true;
  if(indexed){await new Promise(resolve=>window.setTimeout(resolve,250));if(run!==searchListingRun)return}
  try{
    const listing=indexed?await searchLeither(q):await listLeitherObjects("/",{recursive:true});
    if(run!==searchListingRun||activeView.value!=="search"||authState.value!=="authenticated")return;
    mergeRemoteListing(listing.objects,"/",true,false,!indexed&&!listing.truncated,snapshot);
    indexedSearch.value=indexed?{query:q.toLowerCase(),ids:new Set(listing.objects.map(object=>object.object_id))}:null;
    if(searchContents.value)void searchFileContents();
    if(listing.truncated)notify(t("Search is limited to the items returned by the node."),6500);
  }catch{if(run===searchListingRun)notify(t("Could not refresh search. Showing saved results."))}
  finally{if(run===searchListingRun)searchLoading.value=false}
}
async function loadFolderChoices(){
  if(demoMode||authState.value!=="authenticated")return;
  const run=++folderChoicesRun,snapshot=listingSnapshot();folderChoicesLoading.value=true;
  try{
    const listing=await listLeitherObjects("/",{recursive:true,foldersOnly:true});
    if(run!==folderChoicesRun||authState.value!=="authenticated")return;
    mergeRemoteListing(listing.objects.filter(object=>object.kind==="folder"),"/",true,true,!listing.truncated,snapshot);
    if(listing.truncated)notify(t("Some destination folders could not be listed."),6500);
  }catch{notify(t("Could not load destination folders. Showing saved folders."))}
  finally{if(run===folderChoicesRun)folderChoicesLoading.value=false}
}
async function loadTrashListing(){
  if(demoMode||authState.value!=="authenticated")return;
  const run=++trashListingRun;
  // Only what was already in Trash when the node was asked: anything trashed from this page
  // while the answer was on its way can be missing from it. A row left without a trash path by
  // a reload during its move counts too: the node's list says where that item really is.
  const asked=new Set(trashItems.value.filter(item=>item.remoteId&&!trashInFlight.value.has(item.id)).map(item=>item.id));
  try{
    const remoteTrash=await listLeitherTrash();
    if(run!==trashListingRun||authState.value!=="authenticated")return;
    const listed=new Set<string>(),covers=new Map<string,RemoteObject>();
    for(const object of remoteTrash){
      const originalPath=object.original_path||object.path;
      const local=items.value.find(item=>item.remoteId===originalPath||item.id===originalPath);
      if(local){local.trashedAt=local.trashedAt||Date.now();local.trashPath=object.trash_path;local.modified=t("Deleted from LifeDrive");local.protected=true;listed.add(local.id)}
      else items.value.push(remoteItem(object,true));
      // A trashed file is read at its trash path, never whatever now holds its old name.
      covers.set(local?.id??object.object_id,{...object,path:object.trash_path??object.path});
    }
    // The node's Trash is the complete list. This browser saves its items across visits, so an
    // entry deleted from another device would otherwise stay here for good, and the node would
    // answer every Restore or Delete forever on it with "not found".
    const gone=new Set<string>();
    for(const item of items.value)if(item.trashedAt&&asked.has(item.id)&&!listed.has(item.id))for(const id of descendants(item.id))gone.add(id);
    if(gone.size)await purge(gone);
    for(const [id,url] of Object.entries(trashThumbs.value))if(!covers.has(id)){releaseObjectUrl(url);delete trashThumbs.value[id];trashThumbSources.delete(id)}
    void awaitCovers([...covers].filter(([id,object])=>["image","video"].includes(remoteMediaKind(object))&&!(trashThumbs.value[id]&&trashThumbSources.get(id)===object.content_id)),
      ([,object])=>fileThumbnail(object),([id,object],url)=>{releaseObjectUrl(trashThumbs.value[id]??"");trashThumbs.value[id]=url;trashThumbSources.set(id,object.content_id??"")},
      ()=>run===trashListingRun&&activeView.value==="trash");
  }catch{notify(t("Could not refresh Trash. Showing any saved items."))}
}
async function loadNodeHealth(){
  try{const health=await getLeitherHealth();installedServerVersion.value=health.server_version??"";nodeId.value=health.node_id??"";nodeZipDownloads.value=health.drive_downloads===1;nodeFileDownloads.value=health.drive_file_downloads===1;relayOrigin.value=nodeZipDownloads.value?await nodeHTTPSDownloadOrigin():""}catch{/* Folder listing reports connection failures. */}
  try{nodeName.value=await getNodeName()}catch{/* The technical details show the node ID until the name is known. */}
}

async function bootstrapOwner(){
  if(demoMode){ownerMid.value="demo-lifeDrive-file-mimei";authState.value="authenticated";await loadOwnerProfile();return}
  await reopenPairing();
}
// A browser keeps its approved pairing across visits. Reopening asks the node
// whose pairing it is. When the node cannot be reached the pairing is kept, so
// the owner can try again rather than scanning a new code.
async function reopenPairing(){
  authBusy.value=true;authState.value="checking";authError.value="";
  try{
    const cachedBinding=await loadHousehold();
    if(!cachedBinding){authState.value="required";return}
    startNodeConnection();
    await adoptPairing(cachedBinding, false);
    await adoptPairing(await householdCall<HouseholdBinding>("identity.get"));
  }catch(error){
    pairingStored.value=Boolean(householdBinding());
    authState.value=pairingStored.value?"authenticated":"required";
    authError.value=error instanceof HouseholdSessionEnded?error.message:t("LifeDrive could not reach your node. This browser is still paired; try again when the node is available.");
  }finally{authBusy.value=false}
}
function reconcileContentReset(){
  fileClipboard.value=null;filesContextMenu.value=null;
  const scope=householdScope(),generation=householdGeneration();if(!scope||(scope===cacheScope&&generation===cacheGeneration))return;
  stopPreviewWork();
  const known=new Set(recovered.value.map(item=>item.id));
  for(const item of items.value)if(item.blobId&&!known.has(item.id))recovered.value.push({...item,remoteId:undefined,parentId:null,trashedAt:null,trashPath:undefined,protected:false,detail:t("Saved in this browser before the drive changed")});
  clearCompletedImages();items.value=[];shares.value=[];remoteObjects.value={};sharedLinks.value=[];pendingDeliveries.value=[];
  folderListingRun++;searchListingRun++;folderChoicesRun++;trashListingRun++;syncedRun++;syncedPageRun++;contentSearchRun++;thumbnailRun++;
  syncedFolders.value=[];backupTrash.value=[];syncedObjects.value=[];syncedPath.value="";for(const url of [...Object.values(syncedThumbs.value),...Object.values(trashThumbs.value)])releaseObjectUrl(url);syncedThumbs.value={};trashThumbs.value={};trashThumbSources.clear();
  folderId.value=null;selected.value=null;modal.value=null;modalItemId.value=null;backupPreview.value=null;clearSelection();releasePreviewUrl();
  cacheScope=scope;cacheGeneration=generation;
  saveDriveState({version:4,contentScope:scope,contentGeneration:generation,recovered:recovered.value,items:[],transfers:transfers.value,shares:[],profiles:{}});
  notify(t("Drive updated. Local copies and unsent files are preserved below."),6500);
}
function contentResetEvent(){reconcileContentReset();if(authState.value==="authenticated")setTimeout(()=>{void syncFromLeither()},0)}
async function adoptPairing(binding:HouseholdBinding, refresh=true){
  reconcileContentReset();
  ownerSession.value={uid:binding.user_id,deviceLabel:binding.label||t("This browser"),publicUsername:binding.display_name};
  pairedBinding.value=binding;ownerMid.value=binding.drive_mid;nodeId.value=binding.node_id;pairingStored.value=false;authState.value="authenticated";
  if(refresh){
    await Promise.all([loadOwnerProfile(),syncFromLeither(),loadNodeHealth(),loadPendingDeliveries()]);
    // After the four above, not beside them: they already share the node's one interpreter, and the
    // sidebar's storage bar needs the limit this reads.
    void loadStorageSettings();void loadConversionFailures();
  }
  retryPendingCancellations();
}
// Said plainly and early. A secure page can reach no node, so every attempt
// below would fail the same way with a different sentence.
const plainHTTPNotice=needsPlainHTTP
  ?t("Open this page over http:// instead. A secure page cannot reach your node directly, and LifeDrive no longer relays anybody's files through a gateway. Try http://{0}{1}", typeof window==="undefined"?"":window.location.host, typeof window==="undefined"?"":window.location.pathname)
  :"";
function stopPairing(){pairingRun++;window.clearTimeout(pairPollTimer);pairCodeReady.value=false}
async function startPairing(){
  if(authBusy.value)return;
  if(plainHTTPNotice){authError.value=plainHTTPNotice;return}
  if(showPairNodeInput){
    const node=pairNodeId.value.trim();
    if(!isNodeId(node)){authError.value=t("Enter a valid 27-character node ID.");return}
    pairNodeId.value=node;
    const url=new URL(window.location.href);url.searchParams.set("n",node);
    window.history.replaceState(window.history.state,"",url);
    linkedNodeId();
  }
  stopPairing();const run=pairingRun;
  authBusy.value=true;authError.value="";pairStatus.value=t("Connecting to your node…");
  try{
    const request=await beginBrowserPairing(pairLabel.value);
    if(run!==pairingRun)return;
    await nextTick();
    if(!pairCanvas.value)return;
    // The QR library is needed only here, so it loads when pairing starts, not with the first page.
    const {default:QRCode}=await import("qrcode");
    await QRCode.toCanvas(pairCanvas.value,request.payload,{width:232,margin:1});
    pairCodeReady.value=true;pairStatus.value=t("Scan this code in LifeDrive on your phone, then approve this browser.");
    const poll=async()=>{
      if(run!==pairingRun)return;
      if(Date.now()/1000>=request.expires){stopPairing();pairStatus.value="";authError.value=t("This code expired. Show a new code.");return}
      try{
        const result=await finishBrowserPairing();
        if(run!==pairingRun)return;
        if(result.user_id){stopPairing();pairStatus.value="";await adoptPairing(result);return}
        pairStatus.value=t("Waiting for approval on your phone…");
      }catch(error){if(run!==pairingRun)return;pairStatus.value=error instanceof Error?error.message:t("The node did not respond. Retrying…")}
      pairPollTimer=window.setTimeout(poll,3000);
    };
    pairPollTimer=window.setTimeout(poll,3000);
  }catch(error){if(run===pairingRun){pairStatus.value="";authError.value=error instanceof Error?error.message:t("LifeDrive could not prepare a pairing code.")}}
  finally{authBusy.value=false}
}
async function loadStorageSettings(){
  if(authState.value!=="authenticated"||storageBusy.value||!pairedBinding.value?.administrator)return;
  storageBusy.value=true;storageError.value="";
  try{const settings=await getStorageSettings();storageSettings.value=settings;storageLimitGb.value=String(settings.storage_max_gb||Math.max(1,Math.round(settings.storage_max_bytes/1e9)));storageRestartRequired.value=settings.usage_available?settings.restart_required:storageRestartRequired.value||settings.restart_required}
  catch{storageError.value=t("The storage limit is unavailable. Check that Leither can read its datastore configuration.")}
  finally{storageBusy.value=false}
}
async function saveStorageLimit(){
  const value=storageLimitGb.value.trim(),numeric=Number(value);
  if(storageBusy.value||!/^\d+$/.test(value)||!Number.isSafeInteger(numeric)||numeric<=0){storageError.value=t("Enter a whole number of gigabytes greater than zero.");return}
  storageBusy.value=true;storageSaving.value=true;storageError.value="";
  try{const settings=await setStorageMax(value);storageSettings.value=settings;storageLimitGb.value=String(settings.storage_max_gb);storageRestartRequired.value=true;notify(t("Storage limit saved. Restart the Leither service or the server to apply it."),6500)}
  catch(error){const code=error instanceof Error?error.message:"";storageError.value=code.includes("limit_below_usage")?t("Choose a limit larger than the data already stored on this Leither node."):t("The storage limit could not be saved on the Leither node.")}
  finally{storageSaving.value=false;storageBusy.value=false}
}
function openProfile(){
  const current=activeProfile.value;
  profileDisplayName.value=current?.displayName||ownerSession.value?.publicUsername||"";
  profileBio.value=current?.bio||"";
  profileAvatarDataUrl.value=current?.avatarDataUrl||"";
  profileAvatarFile.value=null;profileAvatarError.value="";profileCropSource.value="";
  profileSaveError.value="";
  modal.value="profile";
}
// The paired node, not the page's origin: drive.lepan.org serves no /ipfs.
function avatarUrl(cid?:string){return cid?`${nodeUrl()}/ipfs/${encodeURIComponent(cid)}`:""}
function chooseProfileAvatar(){profileFileInput.value?.click()}
function readAvatarFile(file:File){return new Promise<string>((resolve,reject)=>{const reader=new FileReader();reader.onload=()=>typeof reader.result==="string"?resolve(reader.result):reject(new Error(t("invalid image")));reader.onerror=()=>reject(reader.error??new Error(t("image read failed")));reader.readAsDataURL(file)})}
async function onProfileAvatar(event:Event){
  const input=event.target as HTMLInputElement,file=input.files?.[0];input.value="";if(!file)return;
  profileAvatarError.value="";
  if(!["image/jpeg","image/png","image/webp","image/gif","image/avif"].includes(file.type)){profileAvatarError.value=t("Choose a JPG, PNG, WebP, GIF, or AVIF image.");return}
  if(file.size>1_500_000){profileAvatarError.value=t("Choose an image smaller than 1.5 MB.");return}
  // The photo is framed first; only the framed square becomes the avatar.
  try{profileCropSource.value=await readAvatarFile(file)}catch{profileAvatarError.value=t("That image could not be opened.")}
}
async function applyProfileCrop(photo:Blob){
  const file=new File([photo],"profile.jpg",{type:"image/jpeg"});
  try{profileAvatarDataUrl.value=await readAvatarFile(file);profileAvatarFile.value=file;profileCropSource.value=""}catch{profileAvatarError.value=t("That image could not be opened.");profileCropSource.value=""}
}

// A shared link carries only an opaque token: the drive MID and the item path
// stay out of the URL. share_open resolves it after checking expiry and the
// distinct-browser count, then returns the locator the page reads over /mm/.
function formatShareExpiry(value:string){const parsed=Date.parse(value);return Number.isFinite(parsed)?new Date(parsed).toLocaleString(language.value):value}
function shareNodeId(){return [nodeId.value,linkedNodeId()].find(isNodeId)??""}
function shareLinkFor(token:string){
  if(!demoMode){
    const node=shareNodeId();
    // Use the same public link as the native apps. Its landing page opens
    // the app or forwards browser visitors to the node's web client.
    return node?`https://lepan.org/share/${encodeURIComponent(token)}?n=${encodeURIComponent(node)}`:"";
  }
  // Rewrite ver to "last": the owner's current browsing version must not be
  // pinned into a link someone else opens later. It is rewritten rather than
  // dropped because the node's /entry rejects a request with no ver at all
  // ("no manifest for app <aid> ver "), so removing it breaks the link.
  const params=new URLSearchParams(location.search);
  if(params.has("ver"))params.set("ver","last");
  const query=params.toString();
  return `${location.origin}${location.pathname}${query?`?${query}`:""}#share=${encodeURIComponent(token)}`;
}

async function loadOwnerProfile(){
  const session=ownerSession.value;if(!session)return;
  if(demoMode){profile.value=profiles.value[session.uid]??{mid:"demo-user-profile-mimei",displayName:t("Local Owner"),bio:t("Keeping family memories close."),avatarDataUrl:"",updatedAt:Date.now()};return}
  try{
    const result=await getOwnerProfile(),savedProfile=result.profile;
    profile.value={mid:result.profile_mid,displayName:result.exists?savedProfile.display_name:session.publicUsername,bio:result.exists?savedProfile.bio:"",avatarDataUrl:result.exists?avatarUrl(savedProfile.avatar_cid):"",updatedAt:result.exists?Date.parse(savedProfile.updated_at)||Date.now():0};
  }catch{profile.value={mid:"",displayName:session.publicUsername,bio:"",avatarDataUrl:"",updatedAt:0}}
}
async function saveProfile(){
  const session=ownerSession.value,displayName=profileDisplayName.value.trim();if(profileSaving.value||profileSavePending.value||!session||!displayName)return;
  profileSaving.value=true;profileSaveError.value="";
  const previousProfile=profile.value,avatarFile=profileAvatarFile.value;
  const next={mid:profile.value?.mid??"",displayName,bio:profileBio.value.trim(),avatarDataUrl:profileAvatarDataUrl.value,updatedAt:Date.now()};
  if(demoMode){profiles.value={...profiles.value,[session.uid]:next};profile.value=next;profileSaving.value=false;modal.value=null;notify(t("Demo profile saved in this browser."));return}
  profile.value=next;profileSaving.value=false;profileSavePending.value=true;modal.value=null;notify(t("Saving your profile in the background…"),60000);
  try{
      const savedProfile=await (avatarFile
        ?uploadProfileAvatar(avatarFile,{displayName:next.displayName,bio:next.bio})
        :setOwnerProfile({displayName:next.displayName,bio:next.bio,avatarAction:profileAvatarDataUrl.value?"keep":"remove"}));
      profile.value={...next,displayName:savedProfile.display_name,bio:savedProfile.bio,avatarDataUrl:avatarUrl(savedProfile.avatar_cid),updatedAt:Date.parse(savedProfile.updated_at)||Date.now()};
      profileAvatarFile.value=null;notify(t("Profile saved privately on your LifeDrive node."));
  }catch{profile.value=previousProfile;profileSaveError.value=t("Your profile could not be saved on the LifeDrive node.");if(modal.value===null)modal.value="profile";notify(t("Your profile could not be saved. Open your profile and try again."),6500)}
  finally{profileSaving.value=false;profileSavePending.value=false}
}
async function signOutOwner(){fileClipboard.value=null;filesContextMenu.value=null;stopPairing();if(!demoMode)await forgetHouseholdDevice();forgetHousehold();pairLabel.value=defaultBrowserName();pairedBinding.value=null;devices.value=[];pendingDevices.value=[];members.value=[];sharedLinks.value=[];pendingDeliveries.value=[];ownerMid.value="";ownerSession.value=null;profile.value=null;storageSettings.value=null;storageLimitGb.value="";storageRestartRequired.value=false;authState.value="required";modal.value=null;selected.value=null;clearSelection();authError.value=""}
const uploadControllers=shallowReactive(new Map<string,AbortController>());
const checkingCancellations=new Set<string>();
const pendingLinkCancellations=computed(()=>transfers.value.filter(transfer=>transfer.status==="cancelling"&&transfer.cancellation?.kind==="link"&&transfer.cancellation.token===activeShareToken.value&&!uploadControllers.has(transfer.id)));
async function settleCancellation(transfer:Transfer,result:UploadCancellationResult){
  if(result==="pending"){
    updateTransfer(transfer.id,{status:"cancelling",detail:t("Cancellation pending. Retrying while this page is open."),saving:false});
    scheduleCancellationRetry();
    return;
  }
  if(result==="saving"){
    updateTransfer(transfer.id,{status:"complete",progress:100,saving:false,cancellation:undefined,detail:t("Upload is complete. The server is saving the file.")});
    notify(t("This file has already finished uploading. It may still be saving on the server, so it could not be cancelled."),6500);
    if(transfer.itemId)void syncFromLeither();
    return;
  }
  const local=transfer.itemId?items.value.find(item=>item.id===transfer.itemId&&!item.remoteId):undefined;
  if(local)await purge(new Set([local.id])).catch(()=>{});
  transfers.value=transfers.value.filter(entry=>entry.id!==transfer.id);
  notify(t("Upload cancelled."));
}
async function retryCancellation(transfer:Transfer){
  if(uploadControllers.has(transfer.id)||checkingCancellations.has(transfer.id))return;
  checkingCancellations.add(transfer.id);
  try{await settleCancellation(transfer,transfer.cancellation?await confirmUploadCancellation(transfer.cancellation):"cancelled")}
  finally{checkingCancellations.delete(transfer.id)}
}
// An unconfirmed cancellation is asked again while the page stays open. It was
// otherwise asked again only on a visibility change, so a page left open kept
// "Cancellation pending" although the node had already aborted the upload.
const cancellationRetryDelay=30_000;
let cancellationRetryTimer=0;
function scheduleCancellationRetry(){
  if(cancellationRetryTimer)return;
  cancellationRetryTimer=window.setTimeout(()=>{cancellationRetryTimer=0;retryPendingCancellations()},cancellationRetryDelay);
}
function retryPendingCancellations(){
  if(document.visibilityState!=="visible")return;
  for(const transfer of transfers.value.filter(row=>row.status==="cancelling")){
    const ticket=transfer.cancellation;
    if(shareVisit.value){
      if(ticket?.kind!=="link"||ticket.token!==activeShareToken.value||ticket.node!==nodeUrl())continue;
    }else if(ticket?.kind==="link"||authState.value!=="authenticated")continue;
    void retryCancellation(transfer);
  }
}
// Network-drive downloads on the Transfers page. One the node streams goes straight to the browser's
// own downloads, so the node is asked how far it has got (downloadId, kept over a reload); one this
// page assembles reports its own progress and is cancelled through downloadCancels.
const downloadCancels=new Map<string,()=>void>(),downloadSamples=new Map<string,{at:number;bytes:number}[]>();
let downloadPollTimer:number|undefined;
function showDownloadProgress(id:string,done:number,total:number){
  const now=Date.now(),before=downloadSamples.get(id)??[];
  // Speed over the last ten seconds or so; a resumed download starts measuring again.
  const samples=done<(before.at(-1)?.bytes??0)?[]:[...before];
  samples.push({at:now,bytes:done});
  while(samples.length>2&&now-samples[1]!.at>=10000)samples.shift();
  downloadSamples.set(id,samples);
  const elapsed=now-samples[0]!.at,rate=elapsed>=1000?Math.round((done-samples[0]!.bytes)/elapsed*1000):0;
  updateTransfer(id,{status:"active",progress:total?Math.min(99,Math.floor(done/total*100)):0,
    detail:total?`${formatSize(done)} / ${formatSize(total)}`:t("Preparing file…"),speed:samples.length>1&&elapsed>=1000?`${formatSize(rate)}/s`:undefined});
}
function endDownload(id:string,status:"complete"|"failed"|"cancelled",size=0){
  downloadCancels.delete(id);downloadSamples.delete(id);
  if(status==="cancelled")transfers.value=transfers.value.filter(row=>row.id!==id);
  else if(status==="failed")updateTransfer(id,{status,speed:undefined,detail:t("Interrupted before completion")});
  else updateTransfer(id,{status,speed:undefined,progress:100,detail:size?t("{0} · Downloaded",formatSize(size)):t("Downloaded")});
}
const trackDownload:TrackDownload=({name,size,folder,id:downloadId,cancel}):DownloadRow=>{
  const id=`d_${randomId()}`;let known=size;
  transfers.value.unshift({id,name,detail:t("Preparing file…"),progress:0,status:"active",kind:folder?"folder":fileKind(name),download:true,downloadId});
  if(cancel)downloadCancels.set(id,cancel);
  if(downloadId)scheduleDownloadPoll(1000);
  return{progress:(done,total)=>{known=total;showDownloadProgress(id,done,total)},end:status=>endDownload(id,status,known)};
};
function scheduleDownloadPoll(delay:number){clearTimeout(downloadPollTimer);downloadPollTimer=window.setTimeout(()=>void pollDownloads(),delay)}
const polledDownloads=()=>transfers.value.filter(row=>row.downloadId&&(row.status==="active"||row.status==="paused"));
async function pollDownloads(){
  const rows=polledDownloads().slice(0,100);if(!rows.length)return;
  let delay=2000;
  try{
    const reply=await householdCall<{downloads:{id:string;state:string;idle:number;sent:number;total:number}[]}>("network.download_status",{ids:JSON.stringify(rows.map(row=>row.downloadId))});
    for(const row of rows){
      const held=reply.downloads.find(entry=>entry.id===row.downloadId);
      if(held?.state==="done")endDownload(row.id,"complete",held.total);
      // Paused or cancelled in the browser, or cut off: the node cannot tell which, only that nobody
      // has asked for more. The browser may still continue it, so it is given two minutes.
      else if(!held||held.state==="stopped"&&held.idle>=120)endDownload(row.id,"failed");
      else if(held.state==="stopped"){downloadSamples.delete(row.id);updateTransfer(row.id,{status:"paused",speed:undefined,detail:t("Paused")})}
      else showDownloadProgress(row.id,held.sent,held.total);
    }
  }catch{delay=5000/* The download does not depend on this page; ask again. */}
  if(polledDownloads().length)scheduleDownloadPoll(delay);
}
async function cancelDownload(transfer:Transfer){
  const cancel=downloadCancels.get(transfer.id);
  if(cancel){cancel();return}
  try{await householdCall("network.download_cancel",{id:transfer.downloadId??""});endDownload(transfer.id,"cancelled");notify(t("Download cancelled."))}
  catch(error){notify(t((error as Error).message))}
}
function cancelUpload(id:string){
  const transfer=transfers.value.find(row=>row.id===id);if(!transfer)return;
  if(transfer.download){void cancelDownload(transfer);return}
  if(transfer.saving){notify(t("This file has already finished uploading. It may still be saving on the server, so it could not be cancelled."));return}
  updateTransfer(id,{status:"cancelling",detail:t("Cancellation pending. Retrying while this page is open.")});
  const controller=uploadControllers.get(id);
  if(controller)controller.abort();else void retryCancellation(transfer);
}
// Files picked, dropped or pasted while an upload runs join one queue and are
// sent after it, one at a time, instead of being turned away. Each job keeps
// the household generation it was added under.
type UploadJob = UploadCandidate & { kind:string; transfer:Transfer; uploadGeneration:ReturnType<typeof householdGeneration>; done:()=>void };
const uploadQueue:UploadJob[]=[];
// Resolves when these files have been sent, failed or cancelled.
async function runUploads(candidates:UploadCandidate[]){
  if(clipboardBusy.value||!candidates.length)return false;
  const uploadGeneration=householdGeneration();
  const settled:Promise<void>[]=[];
  const jobs:UploadJob[]=candidates.map(candidate=>{
    const kind=fileKind(candidate.file.name,candidate.file.type);let done=()=>{};
    settled.push(new Promise<void>(resolve=>{done=resolve}));
    return{...candidate,kind,uploadGeneration,done,transfer:{id:`t_${randomId()}`,name:candidate.file.name,detail:t("{0} · Waiting to upload", formatSize(candidate.file.size)),progress:1,status:"active",kind} as Transfer};
  });
  for(const job of jobs)uploadControllers.set(job.transfer.id,new AbortController());
  transfers.value.unshift(...jobs.map(job=>job.transfer));
  uploadQueue.push(...jobs);
  if(uploadRunning.value)notify(t("{0} file{1} added to the upload queue.", jobs.length, jobs.length===1?"":"s"),5200);
  else{
    notify(t("{0} file{1} uploading in the background. Keep this page open until finished, especially for large files.", jobs.length, jobs.length===1?" is":"s are"),6500);
    void drainUploads();
  }
  await Promise.all(settled);
  return true;
}
async function drainUploads(){
  uploadRunning.value=true;
  let completed=0,failed=0,cancelled=0;
  try{
    // The queue is read between files, so jobs added meanwhile are sent too.
    // uploadRunning is cleared in the same turn that finds it empty, so a job
    // added later always starts a new pass.
    for(let job=uploadQueue.shift();job;job=uploadQueue.shift()){
      const {file,parentPath,parentId,kind,transfer,uploadGeneration}=job;
      const controller=uploadControllers.get(transfer.id)!;
      if(controller.signal.aborted){uploadControllers.delete(transfer.id);try{await settleCancellation(transfer,"cancelled")}finally{job.done()}cancelled++;continue}
      const blobId=`blob_${randomId()}`,objectId=`file_${randomId()}`;
      let local:Item|null=null;
      updateTransfer(transfer.id,{detail:t("{0} · Preparing upload", formatSize(file.size))});
      try{
        await putFileBlob(blobId,file);
        controller.signal.throwIfAborted();
        const ts=Date.now();
        local={id:objectId,name:file.name,kind,parentId,sizeBytes:file.size,size:formatSize(file.size),modified:t("Just now"),modifiedAt:ts,detail:t("Saved locally · Sending to LifeDrive"),accent:accent(kind),protected:false,blobId,mimeType:file.type};items.value.unshift(local);
        updateTransfer(transfer.id,{detail:t("{0} · Sending to LifeDrive", formatSize(file.size)),itemId:objectId});
        if(uploadGeneration!==householdGeneration()){recovered.value.push({...local,parentId:null});items.value=items.value.filter(item=>item.id!==local!.id);throw new ContentChanged()}
        const remote=await uploadToLeither(file,{parentPath,kind},progress=>updateTransfer(transfer.id,{progress,detail:`${formatSize(file.size)} · ${progress>=95?t("Finalizing on your server"):t("Sending to LifeDrive")}`}),controller.signal,{
          checkpoint:ticket=>updateTransfer(transfer.id,{cancellation:{...ticket}}),
          saving:()=>{controller.signal.throwIfAborted();updateTransfer(transfer.id,{saving:true,detail:t("Upload is complete. The server is saving the file.")})},
        });
        remoteObjects.value[remote.object_id]=remote;Object.assign(local,{detail:t("Stored on LifeDrive · Direct Leither File path"),protected:true,remoteId:remote.object_id});
        updateTransfer(transfer.id,{status:"complete",progress:100,saving:false,cancellation:undefined,detail:t("{0} · Stored on LifeDrive", formatSize(file.size))});completed++;
      }catch(error){
        if(controller.signal.aborted){
          if(!local)await deleteFileBlob(blobId).catch(()=>{});
          await settleCancellation(transfer,error instanceof CancelledUpload?error.result:"cancelled");
          cancelled++;
        }else{
          const code=error instanceof Error?error.message:"lifedrive.remote.unavailable";
          if(local)local.detail=t("Saved locally · LifeDrive upload failed");
          updateTransfer(transfer.id,{status:"failed",saving:false,detail:t("{0}Upload failed · {1}", local?t("Saved locally · "):"", code)});failed++;
        }
      }finally{uploadControllers.delete(transfer.id);job.done()}
    }
  }finally{
    uploadRunning.value=false;
    // A pass that throws must not leave queued callers waiting for ever.
    for(const job of uploadQueue.splice(0))job.done();
    void refreshThumbnails();
  }
  if(cancelled)void syncFromLeither();
  if(!failed&&completed)notify(t("{0} file{1} uploaded to LifeDrive.", completed, completed===1?"":"s"));
  else if(completed)notify(t("{0} uploaded; {1} need{2} attention in Transfers.", completed, failed, failed===1?"s":""),5200);
  else if(failed)notify(t("{0} upload{1} failed. Open Transfers for details.", failed, failed===1?"":"s"),5200);
}
async function upload(){
  if(!pendingFiles.value.length)return;
  const parentPath=folderPath(currentFolder.value),parentId=folderId.value;
  const candidates=pendingFiles.value.map(file=>({file,parentPath,parentId}));
  pendingFiles.value=[];modal.value=null;
  await runUploads(candidates);
}
async function onDriveDrop(event:DragEvent){
  driveDragDepth=0;driveDropActive.value=false;
  const dataTransfer=event.dataTransfer;if(!dataTransfer)return;
  const basePath=folderPath(currentFolder.value),baseParentId=folderId.value;
  try{
    const dropped=await collectDroppedFiles(dataTransfer);
    if(!dropped.files.length&&!dropped.directories.length){notify(t("No readable files or folders were dropped."));return}
    const directories=[...new Set(dropped.directories)].sort((a,b)=>a.split("/").length-b.split("/").length||a.localeCompare(b));
    if(directories.length){
      notify(t("Preparing {0} folder{1} on LifeDrive…", directories.length, directories.length===1?"":"s"),5200);
      for(const relativePath of directories){
        const parts=relativePath.split("/").filter(Boolean),name=parts.pop();
        if(name){
          const parentPath=joinRemotePath(basePath,parts.join("/"));
          const {object}=await createFolderOnLeither(name,parentPath);
          // Cache each newly created parent; shallow refresh does not fetch its descendants.
          mergeRemoteListing([object],parentPath,false,false,false);
        }
      }
      await syncFromLeither();
    }
    if(!dropped.files.length){notify(t("{0} folder{1} added to LifeDrive.", directories.length, directories.length===1?"":"s"));return}
    const candidates=dropped.files.map(({file,relativePath})=>{
      const parentPath=joinRemotePath(basePath,relativeParent(relativePath));
      const parentId=parentPath===basePath?baseParentId:items.value.find(item=>item.kind==="folder"&&!item.trashedAt&&(item.remoteId===parentPath||itemPath(item)===parentPath))?.id??baseParentId;
      return{file,parentPath,parentId};
    });
    await runUploads(candidates);
    if(directories.length)await syncFromLeither();
  }catch{notify(t("The dropped items could not be prepared for upload."),5200)}
}
function warnBeforeUnload(event:BeforeUnloadEvent){if(!uploadRunning.value&&!clipboardBusy.value)return;event.preventDefault();event.returnValue=""}
async function createFolder(){
  const name=folderName.value.trim();if(!name)return;
  const local:Item={id:`fld_${randomId()}`,name,kind:"folder",parentId:folderId.value,sizeBytes:0,size:t("Empty folder"),modified:t("Just now"),modifiedAt:Date.now(),detail:t("Saved locally · Sending to LifeDrive"),accent:"folder-new",protected:false};
  items.value.unshift(local);folderName.value="";modal.value=null;
  try{const {object:remote,changed}=await createFolderOnLeither(name,folderPath(currentFolder.value));remoteObjects.value[remote.object_id]=remote;Object.assign(local,{detail:t("Stored on LifeDrive · Direct Leither File path"),protected:true,remoteId:remote.object_id});notify(changed?t("{0} created on LifeDrive.", name):t("{0} was already in your LifeDrive.", name))}
  catch(error){const code=error instanceof Error?error.message:"lifedrive.remote.unavailable";local.detail=t("Saved locally · LifeDrive folder creation failed");notify(t("{0} was saved locally. LifeDrive refused it: {1}", name, code))}
}
function saveBlob(blob:Blob,name:string){
  const url=URL.createObjectURL(blob),a=document.createElement("a");a.href=url;a.download=name;a.style.display="none";document.body.appendChild(a);a.click();a.remove();setTimeout(()=>URL.revokeObjectURL(url),1000);
}
// A node that reports drive_downloads streams a folder, or a selection, as one ZIP that the browser
// saves as it arrives: nothing is held here, there is no 4 GiB limit, and a selection is one download
// instead of one per file (each of which the browser may ask about). For a node without it, the
// browser lists the tree and reads each file the way a single-file download does, then stores them
// in one ZIP. The listing is paged to completion or fails, so an archive is never silently partial.
// A node with drive_file_downloads streams one file as itself through the same relay, so the
// browser downloads it like a shared file: no time limit, nothing held in the page, and it resumes.
const batchDownloadRunning=ref(false),nodeZipDownloads=ref(false),nodeFileDownloads=ref(false),relayOrigin=ref("");
// The relay is the identity service's HTTPS download port (8443 unless the owner sets another), which only a node with its own
// certificate has. Without one, these downloads take the path an older node uses, over the Leither
// port (a folder ZIP of up to 4 GiB built here).
const relayZip=()=>nodeZipDownloads.value&&!!relayOrigin.value,relayFile=()=>nodeFileDownloads.value&&!!relayOrigin.value;
async function downloadOnNode(chosen:Item[]){
  try{
    notify(t("Preparing {0}…",chosen.length===1?chosen[0]!.name:currentFolder.value?.name??t("Files")),60000);
    // Asked again here: the page may have moved to the node's LAN address since health.
    const origin=await nodeHTTPSDownloadOrigin();if(!origin)throw new Error("lifedrive.download.unavailable");
    const archive=await driveDownloadUrl(origin,chosen.map(itemPath));
    startNodeDownload(archive.url,archive.name);
    notify(t("{0} is downloading. Your browser shows its progress.",archive.name),6500);
    return true;
  }catch(error){
    notify(error instanceof Error&&error.message.includes("too_large")?t("This folder is too large for one ZIP file. Download its subfolders separately."):chosen.length===1&&chosen[0]!.kind!=="folder"?t("The file could not be read from LifeDrive."):t("The folder could not be downloaded. Try again."),6500);
    return false;
  }
}
let folderZipRunning=false;
// A folder ZIP is built here one file at a time and can take a while, so the toast carries a Cancel
// button while one runs. Cancelling stops reading further files and saves nothing.
const folderTask=ref<AbortController|null>(null);
function startFolderTask(){const controller=new AbortController();folderTask.value=controller;return controller}
function endFolderTask(controller:AbortController){if(folderTask.value===controller)folderTask.value=null}
function cancelFolderTask(){folderTask.value?.abort()}
async function downloadFolder(item:Item){
  if(item.remoteId&&relayZip())return downloadOnNode([item]);
  if(folderZipRunning){notify(t("A folder download is already in progress."));return false}
  folderZipRunning=true;
  const task=startFolderTask(),signal=task.signal;
  try{
    if(!item.remoteId){
      const zip=new ZipBuilder();
      notify(t("Preparing {0}…",item.name),60000);
      async function addLocal(entry:Item,path:string):Promise<void>{
        signal.throwIfAborted();
        if(entry.kind==="folder"){
          zip.addDirectory(path,entry.modifiedAt);
          for(const child of items.value.filter(candidate=>candidate.parentId===entry.id&&!candidate.trashedAt))await addLocal(child,`${path}/${child.name}`);
        }else{
          const blob=await downloadBlob(entry);
          if(!blob)throw new Error("File unavailable");
          await zip.addFile(path,blob,entry.modifiedAt);
        }
      }
      await addLocal(item,item.name);
      saveBlob(zip.finish(),`${item.name}.zip`);
      notify(t("{0} downloaded as a ZIP file.",item.name));
      return true;
    }
    const root=itemPath(item);
    notify(t("Preparing {0}…",item.name),60000);
    const below=(await listLeitherObjects(root,{recursive:true})).objects.filter(object=>object.path.startsWith(root+"/"));
    signal.throwIfAborted();
    const files=below.filter(object=>object.kind!=="folder"),zip=new ZipBuilder();
    zip.addDirectory(item.name,Date.now());
    for(const object of below)if(object.kind==="folder")zip.addDirectory(`${item.name}/${object.path.slice(root.length+1)}`,remoteDate(object.modified_at)||Date.now());
    let done=0;
    for(const object of files){
      signal.throwIfAborted();
      notify(t("Adding file {0} of {1}…",++done,files.length),60000);
      await zip.addFile(`${item.name}/${object.path.slice(root.length+1)}`,await readFromLeither(object,"files",signal),remoteDate(object.modified_at)||Date.now());
    }
    signal.throwIfAborted();
    saveBlob(zip.finish(),`${item.name}.zip`);
    notify(t("{0} downloaded as a ZIP file.",item.name));
    return true;
  }catch(error){
    notify(signal.aborted?t("Download cancelled."):error instanceof ZipTooLarge?t("This folder is too large for one ZIP file. Download its subfolders separately."):t("The folder could not be downloaded. Try again."),6500);
    return false;
  }finally{folderZipRunning=false;endFolderTask(task)}
}
async function downloadBlob(item:Item){
  const blob=await ensureItemBlob(item);
  return blob??(item.demo?new Blob([t("Inoku demo item\nName: {0}\n{1}\n", item.name, item.detail)],{type:"text/plain"}):null);
}
async function download(item:Item){
  if(item.kind==="folder")return downloadFolder(item);
  const share=activeShareToken.value&&location.hash===`#share=${activeShareToken.value}`?shares.value.find(candidate=>candidate.token===activeShareToken.value&&candidate.itemId===item.id):undefined;
  if(share&&share.expiresAt&&share.expiresAt<=Date.now()){notify(t("This share link has expired."));return false}
  if(share&&share.maxDownloads&&share.downloads>=share.maxDownloads){notify(t("This share link has reached its download limit."));return false}
  if(!share&&item.remoteId&&relayFile())return downloadOnNode([item]);
  const blob=await downloadBlob(item);if(!blob){notify(t("The file could not be read from LifeDrive."));return false}
  saveBlob(blob,item.name);
  if(share)share.downloads+=1;
  notify(share?`${item.name} downloaded · ${share.maxDownloads-share.downloads} remaining.`:`${item.name} downloaded.`);
  return true;
}
async function downloadSelected(){
  if(batchDownloadRunning.value||folderZipRunning)return;
  const chosen=[...selectedItems.value];if(!chosen.length)return;
  batchDownloadRunning.value=true;
  if(relayZip()&&chosen.every(item=>item.remoteId)&&(chosen.length>1||chosen[0]!.kind==="folder")){
    try{await downloadOnNode(chosen)}finally{batchDownloadRunning.value=false}
    return;
  }
  let completed=0;
  try{
    for(const item of chosen){
      try{if(await download(item))completed++}catch{/* Continue with the remaining selected items. */}
    }
    notify(t("{0} of {1} downloads started.",completed,chosen.length),6500);
  }finally{batchDownloadRunning.value=false}
}
function openRename(item:Item){modalItemId.value=item.id;editName.value=item.name;menuId.value=null;modal.value="rename"}
async function rename(){
  const item=modalItem.value,name=editName.value.trim();if(!item||!name)return;const wasRemote=Boolean(item.remoteId);
  if(items.value.some(candidate=>candidate.id!==item.id&&candidate.parentId===item.parentId&&!candidate.trashedAt&&candidate.name===name))return notify(t("An item with that name already exists here."));
  try{if(item.remoteId){const parent=item.parentId?items.value.find(candidate=>candidate.id===item.parentId)??null:null,result=await moveOnLeither(item.remoteId,folderPath(parent),name);replaceRemotePrefix(result.source_path,result.destination_path)}item.name=name;item.modified=t("Just now");item.modifiedAt=Date.now();modal.value=null;notify(wasRemote?t("Item renamed on LifeDrive."):t("Item renamed locally."))}
  catch{notify(t("Rename could not be completed on LifeDrive."))}
}
function descendants(id:string){const out=new Set([id]);let changed=true;while(changed){changed=false;for(const i of items.value)if(i.parentId&&out.has(i.parentId)&&!out.has(i.id)){out.add(i.id);changed=true}}return out}
// Destinations by path, like the phones' folder sheet: a nested folder reads unambiguously.
function destinationChoices(folders:Item[]){return folders.map(folder=>({id:folder.id,path:folderPath(folder)})).sort((a,b)=>a.path.localeCompare(b.path))}
const moveFolders=computed(()=>{const excluded=modalItem.value?descendants(modalItem.value.id):new Set<string>();return destinationChoices(items.value.filter(i=>i.kind==="folder"&&!i.trashedAt&&!excluded.has(i.id)))});
const batchMoveFolders=computed(()=>{const excluded=new Set<string>();for(const item of selectedItems.value)for(const id of descendants(item.id))excluded.add(id);return destinationChoices(items.value.filter(item=>item.kind==="folder"&&!item.trashedAt&&!excluded.has(item.id)))});
const batchDestinationUnchanged=computed(()=>(destination.value==="root"?null:destination.value)===folderId.value);
function openMove(item:Item){modalItemId.value=item.id;destination.value=item.parentId??"root";menuId.value=null;modal.value="move"}
async function move(){
  const item=modalItem.value;if(!item)return;const wasRemote=Boolean(item.remoteId),parentId=destination.value==="root"?null:destination.value,parent=parentId?items.value.find(candidate=>candidate.id===parentId)??null:null;
  if(items.value.some(candidate=>candidate.id!==item.id&&candidate.parentId===parentId&&!candidate.trashedAt&&candidate.name===item.name))return notify(t("An item with that name already exists there."));
  try{if(item.remoteId){const result=await moveOnLeither(item.remoteId,folderPath(parent),item.name);replaceRemotePrefix(result.source_path,result.destination_path)}item.parentId=parentId;item.modified=t("Just now");item.modifiedAt=Date.now();modal.value=null;selected.value=null;notify(wasRemote?t("Item moved on LifeDrive."):t("Item moved locally."))}
  catch{notify(t("Move could not be completed on LifeDrive."))}
}
function cloneTree(sourceId:string,parentId:string|null,rootName:string,sourcePrefix?:string,destinationPrefix?:string,isRoot=true):Item[]{
  const source=items.value.find(i=>i.id===sourceId);if(!source)return[];const children=items.value.filter(i=>i.parentId===sourceId&&!i.trashedAt),id=`copy_${randomId()}`,remoteId=source.remoteId&&sourcePrefix&&destinationPrefix&&source.remoteId.startsWith(sourcePrefix)?destinationPrefix+source.remoteId.slice(sourcePrefix.length):undefined;
  const copy:Item={...source,id,name:isRoot?rootName:source.name,parentId,modified:t("Just now"),modifiedAt:Date.now(),protected:Boolean(remoteId),trashedAt:null,originalParentId:undefined,trashPath:undefined,remoteId};items.value.push(copy);const made=[copy];for(const child of children)made.push(...cloneTree(child.id,id,rootName,sourcePrefix,destinationPrefix,false));return made;
}
// ⌘C and ⌘V keep a clipboard; the Copy to command asks for a Files folder instead, as the phones do.
function copyEntries(entries:CopiedEntry[]){
  if(!entries.length)return;
  fileClipboard.value={scope:householdScope(),generation:householdGeneration(),entries};
  closeFloatingMenus();notify(t("Copied {0} items",entries.length));
}
const copyPending=ref<{scope:string;generation:string;entries:CopiedEntry[]}|null>(null);
// A folder cannot be copied into itself or anything inside it.
const copyFolders=computed(()=>{const excluded=new Set<string>();for(const entry of copyPending.value?.entries??[])if(entry.source==="files")for(const id of descendants(entry.item.id))excluded.add(id);return destinationChoices(items.value.filter(item=>item.kind==="folder"&&!item.trashedAt&&!excluded.has(item.id)))});
const copySubject=computed(()=>{const entries=copyPending.value?.entries??[],only=entries.length===1?entries[0]:undefined;return !only?t("{0} items",entries.length):only.source==="files"?only.item.name:only.source==="backups"?only.object.display_name:only.entry.name});
function openCopyTo(entries:CopiedEntry[]){
  if(!entries.length)return;
  closeFloatingMenus();
  copyPending.value={scope:householdScope(),generation:householdGeneration(),entries};
  destination.value=(activeView.value==="files"?folderId.value:null)??"root";modal.value="copyTo";
}
async function copyToDestination(){
  const copied=copyPending.value;if(!copied)return;
  const parentId=destination.value==="root"?null:destination.value,parent=parentId?items.value.find(item=>item.id===parentId)??null:null;
  modal.value=null;copyPending.value=null;clearSelection();
  await copyInto(copied,parent,false);
}
function copyItem(item:Item){openCopyTo([{source:"files",item:{...item}}])}
function copySelected(){openCopyTo(selectedItems.value.map(item=>({source:"files",item:{...item}})))}
function copyNetworkItems(drive:NetworkDrive,entries:NetworkEntry[]){openCopyTo(entries.map(entry=>({source:"network",drive:{...drive},entry:{...entry}})))}
function openFilesContextMenu(event:MouseEvent){
  if((event.target as HTMLElement).closest(".file-card,.file-row,input,textarea,select"))return;
  event.preventDefault();closeFloatingMenus();filesContextMenu.value={x:Math.max(8,Math.min(event.clientX,window.innerWidth-220)),y:Math.max(8,Math.min(event.clientY,window.innerHeight-70))};
}
// A name not yet in `occupied` ("name copy.ext", "name copy 2.ext", ...), which it then joins.
function freeName(occupied:Set<string>,name:string,folder:boolean){
  if(!occupied.has(name)){occupied.add(name);return name}
  const dot=folder?-1:name.lastIndexOf("."),stem=dot>0?name.slice(0,dot):name,extension=dot>0?name.slice(dot):"";
  let suffix=1,candidate="";do{candidate=`${stem} copy${suffix===1?"":` ${suffix}`}${extension}`;suffix++}while(occupied.has(candidate));occupied.add(candidate);return candidate;
}
async function pasteClipboard(parent:Item|null=currentFolder.value){
  if(!canPaste.value)return;
  await copyInto(fileClipboard.value!,parent,true);
}
// Paste and Copy to share this: the node copies each entry into `parent`, under a free name.
async function copyInto(copied:{scope:string;generation:string;entries:CopiedEntry[]},parent:Item|null,pasting:boolean){
  if(clipboardBusy.value||uploadRunning.value)return;
  const parentPath=folderPath(parent),parentId=parent?.id??null;
  const current=()=>{if(copied.scope!==householdScope()||copied.generation!==householdGeneration())throw new ContentChanged()};
  clipboardBusy.value=true;closeFloatingMenus();let completed=0;let lastError="";
  try{
    current();
    const occupied=new Set(demoMode?items.value.filter(item=>item.parentId===parentId&&!item.trashedAt).map(item=>item.name):(await listLeitherObjects(parentPath)).objects.map(object=>object.display_name));
    current();
    const uniqueName=(name:string,folder:boolean)=>freeName(occupied,name,folder);
    const network=()=>import("./networkDrives");
    async function importNetwork(drive:NetworkDrive,entry:NetworkEntry,path:string,name:string,visited:Set<string>):Promise<void>{
      current();notify(t("Copying {0}…",entry.name),60000);
      if(entry.folder){
        const api=await network();
        // A node that copies whole folders by itself runs the work whether or
        // not this page stays open; old nodes keep the recursive walk below.
        if(api.canImportNetworkFolders()){
          await api.importNetworkFolder(drive,entry,path,name,current);current();return;
        }
        if(visited.has(entry.path))throw new Error("Repeated network folder");visited.add(entry.path);
        const children=await api.browseNetwork(drive,entry.path,true);current();
        const made=await createFolderOnLeither(name,path);current();
        if(!made.changed)throw new Error("Destination folder already exists");
        const target=joinRemotePath(path,name);
        for(const child of children){
          if(!child.path.startsWith(entry.path.replace(/\/$/,"")+"/"))throw new Error("Invalid network path");
          await importNetwork(drive,child,target,child.name,visited);
        }
      }else{
        const api=await network();
        await api.importNetworkFile(drive,entry,path,name,current);current();
      }
    }
    for(const entry of copied.entries){
      try{
        current();
        if(entry.source==="files"){
          const source=items.value.find(item=>item.id===entry.item.id&&!item.trashedAt);if(!source)throw new Error("Source no longer available");
          if(source.kind==="folder"&&parentId&&descendants(source.id).has(parentId))throw new Error("Cannot copy folder into itself");
          const name=uniqueName(source.name,source.kind==="folder");
          if(source.remoteId){const result=await copyOnLeither(source.remoteId,parentPath,name);current();cloneTree(source.id,parentId,name,result.source_path,result.destination_path)}else cloneTree(source.id,parentId,name);
        }else if(entry.source==="backups"){
          const name=uniqueName(entry.object.display_name,entry.object.kind==="folder");
          await copyBackupToFiles(entry.object.path,parentPath,name);current();
        }else{
          const api=await network();current();
          if(!api.canImportNetworkFiles())throw new Error(t("Upgrade this node before copying files from a network drive."));
          await importNetwork(entry.drive,entry.entry,parentPath,uniqueName(entry.entry.name,entry.entry.folder),new Set());
        }
        completed++;
      }catch(error){if(error instanceof ContentChanged)throw error;lastError=error instanceof Error?error.message:""}
    }
    current();if(!demoMode)await syncFromLeither();
    const total=copied.entries.length;
    notify((pasting?t("{0} of {1} items pasted.",completed,total):t("{0} of {1} item{2} copied.",completed,total,total===1?"":"s"))+(lastError?` ${lastError}`:""),6500);
  }catch{notify(pasting?t("Paste could not be completed. Refresh the folder and try again."):t("Copy could not be completed on LifeDrive."),6500)}
  finally{clipboardBusy.value=false}
}
function openBatchMove(){if(!selectedItems.value.length)return;destination.value=folderId.value??"root";modal.value="batchMove"}
async function moveSelected(){
  const chosen=[...selectedItems.value];if(!chosen.length)return;const parentId=destination.value==="root"?null:destination.value,parent=parentId?items.value.find(candidate=>candidate.id===parentId)??null:null,now=Date.now();let completed=0;
  for(const item of chosen){try{if(item.remoteId){const result=await moveOnLeither(item.remoteId,folderPath(parent),item.name);replaceRemotePrefix(result.source_path,result.destination_path)}item.parentId=parentId;item.modified=t("Just now");item.modifiedAt=now;completed++}catch{}}
  modal.value=null;clearSelection();notify(t("{0} of {1} item{2} moved.", completed, chosen.length, chosen.length===1?"":"s"))
}
// Returns how to undo the move, for when the node refuses it.
function markTrashed(item:Item){
  const ids=descendants(item.id),ts=Date.now(),undo:(()=>void)[]=[];
  for(const candidate of items.value)if(ids.has(candidate.id)){
    const {trashedAt,originalParentId,modified,modifiedAt}=candidate;
    undo.push(()=>Object.assign(candidate,{trashedAt,originalParentId,modified,modifiedAt}));
    candidate.trashedAt=ts;candidate.originalParentId=candidate.parentId;candidate.modified=t("Deleted just now");candidate.modifiedAt=ts;
  }
  return ()=>undo.forEach(step=>step());
}
// The item leaves its folder before the first await, so the screen never waits for the node.
// Calls on one node run in the order they were made (nodeCallQueue), so a listing asked for
// after this sees the move, and one already on its way cannot undo it (mergeRemoteListing).
async function trashOne(item:Item){
  const undo=markTrashed(item);
  if(!item.remoteId)return;
  trashInFlight.value.add(item.id);
  try{item.trashPath=(await trashOnLeither(item.remoteId)).trash_path}
  catch(error){undo();throw error}
  finally{trashInFlight.value.delete(item.id)}
}
async function trashItem(item:Item){const wasRemote=Boolean(item.remoteId),moving=trashOne(item);selected.value=null;menuId.value=null;notify(t("{0} moved to Trash{1}.", item.name, wasRemote?t(" on LifeDrive"):t(" locally")));try{await moving}catch{notify(t("The item could not be moved to Trash on LifeDrive."))}}
async function trashSelected(){
  const chosen=[...selectedItems.value];if(!chosen.length)return;
  const moving=Promise.allSettled(chosen.map(trashOne)),plural=chosen.length===1?"":"s";
  clearSelection();notify(t("{0} of {1} item{2} moved to Trash.", chosen.length, chosen.length, plural));
  // Whatever the node refused is back in its folder by now; say so only then.
  const failed=(await moving).filter(result=>result.status==="rejected").length;
  if(failed)notify(t("{0} of {1} item{2} moved to Trash.", chosen.length-failed, chosen.length, plural));
}
async function restore(item:Item){
  const wasRemote=Boolean(item.remoteId&&item.trashPath),originalParentPath=item.remoteId?.slice(0,item.remoteId.lastIndexOf("/"))||"/",parent=items.value.find(i=>!i.trashedAt&&i.kind==="folder"&&(i.id===item.originalParentId||i.remoteId===originalParentPath))??null;
  try{if(item.remoteId&&item.trashPath){const result=await restoreOnLeither(item.trashPath,parent?folderPath(parent):originalParentPath,item.name);replaceRemotePrefix(item.remoteId,result.destination_path)}for(const candidate of items.value)if(descendants(item.id).has(candidate.id))candidate.trashedAt=null;item.parentId=parent?.id??(originalParentPath==="/"?null:originalParentPath);item.trashPath=undefined;item.modified=t("Restored just now");item.modifiedAt=Date.now();notify(`${item.name} restored${wasRemote?t(" on LifeDrive"):t(" locally")}.`)}
  catch{notify(t("The item could not be restored on LifeDrive."))}
}
async function releaseBlobs(gone:Item[]){const used=new Set(items.value.map(i=>i.blobId).filter(Boolean));for(const id of new Set(gone.map(i=>i.blobId).filter(Boolean) as string[]))if(!used.has(id))await deleteFileBlob(id)}
async function purge(ids:Set<string>){const gone=items.value.filter(i=>ids.has(i.id));items.value=items.value.filter(i=>!ids.has(i.id));await releaseBlobs(gone)}
// The row leaves before the first await, and a listing already on its way must not bring it
// back. The browser's own copy goes only once the node has agreed; a refusal returns the row.
async function purgeOne(item:Item){
  const ids=descendants(item.id),gone=items.value.filter(i=>ids.has(i.id));
  trashListingRun++;items.value=items.value.filter(i=>!ids.has(i.id));
  try{if(item.trashPath)await purgeOnLeither(item.trashPath)}
  catch(error){items.value.push(...gone);throw error}
  await releaseBlobs(gone);
}
async function deleteForever(item:Item){if(!confirm(t("Permanently delete “{0}”? This cannot be undone.", item.name)))return;try{await purgeOne(item);notify(t("{0} permanently removed from LifeDrive.", item.name))}catch{notify(t("Permanent deletion failed; the item remains in Trash."))}}
async function emptyTrash(){if(!trashItems.value.length||!confirm(t("Permanently remove every item in Trash?")))return;const roots=[...trashItems.value],total=roots.length;const completed=(await Promise.allSettled(roots.map(purgeOne))).filter(result=>result.status==="fulfilled").length;notify(completed===total?t("Trash emptied."):t("{0} of {1} Trash items permanently removed.", completed, total))}
function localDateTime(time:number){const date=new Date(time),offset=date.getTimezoneOffset()*60000;return new Date(time-offset).toISOString().slice(0,16)}
function randomIndex(length:number){const limit=Math.floor(256/length)*length,bytes=new Uint8Array(1);do{crypto.getRandomValues(bytes)}while(bytes[0]>=limit);return bytes[0]%length}
function generateSharePassword(){
  const upper="ABCDEFGHJKLMNPQRSTUVWXYZ",lower="abcdefghijkmnopqrstuvwxyz",digits="23456789",all=upper+lower+digits,characters=[upper[randomIndex(upper.length)],lower[randomIndex(lower.length)],digits[randomIndex(digits.length)]];
  while(characters.length<6)characters.push(all[randomIndex(all.length)]);
  for(let index=characters.length-1;index>0;index--){const swap=randomIndex(index+1);[characters[index],characters[swap]]=[characters[swap],characters[index]]}
  sharePassword.value=characters.join("");
}
function openShare(item:Item){
  shareItems.value=[];
  networkShareItem.value=null;
  modalItemId.value=item.id;shareExpiryDays.value="7";shareMaxDownloads.value="10";sharePasswordEnabled.value=false;sharePassword.value="";shareCreatedToken.value="";shareLink.value="";shareCopied.value=false;menuId.value=null;modal.value="share";
}
function openSelectedShare(){
  const chosen=selectedItems.value.map(item=>({...item}));if(!chosen.length)return;
  openShare(chosen[0]);shareItems.value=chosen;
}
function openNetworkShare(drive:NetworkDrive,entry:NetworkEntry){
  shareItems.value=[];
  networkShareItem.value={drive:{...drive},entry:{...entry}};modalItemId.value=null;
  shareExpiryDays.value="7";shareMaxDownloads.value="10";
  sharePasswordEnabled.value=false;sharePassword.value="";shareCreatedToken.value="";shareLink.value="";shareCopied.value=false;modal.value="share";
  // The dialog says when a network-drive folder stops at a 4 GB ZIP; refresh whether HTTPS is set up.
  void loadStorageSettings();
}
function toggleSharePassword(){sharePasswordEnabled.value=!sharePasswordEnabled.value;if(sharePasswordEnabled.value&&!sharePassword.value)generateSharePassword()}
function openRequestFiles(item:Item|null){
  modalItemId.value=item?.id??null;shareExpiresAt.value=localDateTime(Date.now()+7*24*60*60*1000);
  requestMaxMb.value=100;requestMaxUploads.value=requestDefaultMaxUploads;requestAutoApprove.value=true;requestPassword.value="";generateRequestPassword();
  shareCreatedToken.value="";shareLink.value="";menuId.value=null;addMenu.value=false;modal.value="requestFiles";
}
function generateRequestPassword(){generateSharePassword();requestPassword.value=sharePassword.value}
// An upload link is a write path, so the node refuses to publish one without a
// password and enforces the size limit on every chunk.
async function createRequestLink(){
  const folder=modalItem.value,expiresAt=Date.parse(shareExpiresAt.value);
  if(!requestSettingsValid.value||!Number.isFinite(expiresAt)||requestBusy.value)return;
  if(!demoMode&&!shareNodeId())return notify(t("The node address is not ready. Reconnect to LifeDrive before creating or copying a share link."));
  requestBusy.value=true;
  try{
    const created=await createShareOnLeither(folder?itemPath(folder):"/","upload",new Date(expiresAt).toISOString(),
      requestMaxUploads.value,requestPassword.value,Math.round(Number(requestMaxMb.value)*1024*1024),requestAutoApprove.value);
    shareCreatedToken.value=created.share.token;shareLink.value=shareLinkFor(created.share.token);
    if(activeView.value==="sharing")void loadShares();
  }catch(error){
    const code=error instanceof Error?error.message:"";
    notify(code.includes("invalid_path")?t("That folder is not on your LifeDrive yet, so it cannot receive files."):
      code.includes("invalid_size_limit")?t("Choose a size limit between 1 MB and {0} MB.", requestFileSizeLimitMb):
      code.includes("password")?t("An upload link needs a password of 4-64 characters."):
      t("LifeDrive could not create that upload link."));
  }
  finally{requestBusy.value=false}
}
async function createShareLink(){
  // expiresAt 0 and maxDownloads 0 mean never and unlimited, here and in ShareRecord.
  const item=modalItem.value,days=wholeNumber(shareExpiryDays.value),maxDownloads=wholeNumber(shareMaxDownloads.value);
  if(shareCreating.value||(!item&&!networkShareItem.value)||!shareSettingsValid.value||days===null||maxDownloads===null)return;
  const expiresAt=days===0?0:Date.now()+days*24*60*60*1000,expiresIso=days===0?"":new Date(expiresAt).toISOString();
  if(!demoMode&&!shareNodeId())return notify(t("The node address is not ready. Reconnect to LifeDrive before creating or copying a share link."));
  shareCreating.value=true;
  try{
    const password=sharePasswordEnabled.value?sharePassword.value:"";
    const network=networkShareItem.value;
    const created=network?await (await import("./liveNetworkShares")).createNetworkShare(network.drive.id,network.entry.path,network.entry.folder?"folder":"file",expiresIso,maxDownloads,password):await createShareOnLeither(itemPath(item!),item!.kind==="folder"?"folder":"file",expiresIso,maxDownloads,password,0,false,shareItems.value.length>1?shareItems.value.map(item=>itemPath(item)):undefined);
    const token=created.share.token;
    const record:ShareRecord={token,itemId:item?.id??"",createdAt:Date.now(),expiresAt,maxDownloads,downloads:0,password:password||undefined};
    shares.value.push(record);shareCreatedToken.value=token;shareLink.value=shareLinkFor(token);
    if(activeView.value==="sharing")void loadShares();
  }catch(error){
    const code=error instanceof Error?error.message:"";
    notify(code.includes("invalid_path")?t("That item is not on your LifeDrive yet, so it cannot be shared."):
      code.includes("lifedrive.share.stage_failed")?t("LifeDrive could not prepare the shared copy on your node. Please try again."):
      code.includes("still being prepared")?t("This file is still being prepared on your node. Try sharing it shortly."):
      t("LifeDrive could not create that share link."));
  }finally{shareCreating.value=false}
}
async function copyLink(){try{await navigator.clipboard.writeText(shareLink.value);modal.value=null;notify(t("Link copied to clipboard."))}catch{notify(t("Copy the selected link manually."))}}
async function copyRequestPassword(){try{await navigator.clipboard.writeText(requestPassword.value);notify(t("Upload password copied."))}catch{notify(t("Copy the password manually."))}}
async function copyCreatedShare(){try{await navigator.clipboard.writeText(shareCreatedText.value);shareCopied.value=true}catch{notify(t("Copy the selected link manually."))}}
async function systemShareCreated(){try{await navigator.share({text:shareCreatedText.value})}catch(error){if(!(error instanceof DOMException&&error.name==="AbortError"))notify(t("Copy the selected link manually."))}}
function retry(){go("files");openUpload();notify(t("Choose the file again to restart its upload."))}
function removeTransfer(t:Transfer){
  // A failed or interrupted upload leaves its local copy in the folder list as Pending, and this was the
  // only thing that could ever clear it. Dismissing the transfer is the user finishing with it, so the
  // copy goes too -- but never an item that reached the node.
  const local=t.status==="failed"&&t.itemId?items.value.find(item=>item.id===t.itemId&&!item.remoteId):undefined;
  if(local){
    if(selected.value?.id===local.id)selected.value=null;
    selectedIds.value=new Set([...selectedIds.value].filter(id=>id!==local.id));
    void purge(new Set([local.id]));
  }
  transfers.value=transfers.value.filter(item=>item.id!==t.id);transferMenuId.value=null;
}
function clearCompleted(){if(!completeTransfers.value.length||!confirm(t("Clear completed transfers from this activity list?")))return;transfers.value=transfers.value.filter(t=>t.status!=="complete");notify(t("Completed transfers cleared."))}
function setKindFilter(kind:"all"|Kind){kindFilter.value=kind;if(kind==="all")protectionFilter.value="all"}
function resetFilters(){kindFilter.value="all";protectionFilter.value="all";sortBy.value="Name";sortAscending.value=true}
function itemLocation(item:Item){return items.value.find(parent=>parent.id===item.parentId)?.name??t("Files")}
function isShareRequest(){return /^#share=([\w-]+)$/.test(location.hash)}
async function openSharedItem(){
  const shareMatch=location.hash.match(/^#share=([\w-]+)$/);
  linkDropActive.value=false;
  linkUploadResult.value=null;
  // A new link must never inherit the previous sender's batch or file list.
  if(linkBatch)clearInterval(linkBatch.heartbeat);
  linkBatch=null;
  linkUploads.value=[];
  linkUploadPaused.value=false;
  shareVisit.value=!!shareMatch;
  if(shareMatch){
    // Resolve through the node: a visitor has no device identity and no local
    // record of the share. share_open enforces expiry and the distinct-browser
    // limit, then returns the locator to read over /mm/.
    modalItemId.value=null;shareAccessBlocked.value=false;
    sharedVisitor.value=null;shareAccessError.value="";
    directUploadPage.value="";
    sharePasswordPrompt.value=false;sharePasswordEntry.value="";
    activeShareToken.value=shareMatch[1];
    await resolveShare("");
    return;
  }
  const itemMatch=location.hash.match(/^#item=(.+)$/);if(!itemMatch)return;const item=items.value.find(candidate=>candidate.id===decodeURIComponent(itemMatch[1])&&!candidate.trashedAt);if(!item)return;folderId.value=item.parentId;go("files");item.kind==="folder"?openFolder(item):openPreview(item)
}
// A password-protected link resolves in two steps: the node reports that a
// password is needed, the visitor supplies it, and the same call runs again. A
// wrong guess costs nothing -- the node checks it before counting the viewer.
async function resolveShare(password:string){
  sharePasswordBusy.value=true;
  const began=performance.now();
  try{
    const query=new URLSearchParams(location.search);
    const sender=query.get("n")??query.get("node");
    if(sender!==null)await useShareNode(sender);
    hideOpenTrace();
    const resolved=await resolveShareToken(activeShareToken.value,password);
    if(resolved.share.kind==="upload"&&isPublicShareGateway()){
      directUploadPage.value=await shareUploadPage(activeShareToken.value);
      if(!directUploadPage.value)throw new Error("lifedrive.share.node_unreachable");
    }
    let url=resolved.share.source==="network"?"":shareContentUrl(resolved.share_mid,resolved.name);
    // A shared file the browser opens itself is fetched from the sender's node
    // on its Leither port, never through this gateway; media plays on this page.
    const kind=fileKind(resolved.name);
    if(url&&resolved.share.kind==="file"&&kind!=="video"&&kind!=="image"&&kind!=="audio"&&isPublicShareGateway()){
      const origin=await shareDownloadOrigin();
      if(!origin)throw new Error("lifedrive.share.node_unreachable");
      url=`${origin}/mm/${encodeURIComponent(resolved.share_mid)}:last/${encodeURIComponent(resolved.name)}`;
    }
    sharedVisitor.value={
      name:resolved.name,kind:resolved.share.kind,source:resolved.share.source,
      url,
      expiresAt:resolved.share.expires_at,maxBytes:Number(resolved.share.max_bytes)||0,
      viewersUsed:resolved.share.viewers_used,maxViewers:resolved.share.max_viewers,
    };
    sharePasswordPrompt.value=false;shareAccessError.value="";linkUploadPassword.value=password;
    retryPendingCancellations();
    // Any other shared file opens directly too: the browser shows or saves it
    // as it would the file itself. replace(), so Back leaves the link instead
    // of reopening it. Media stays on this page -- see sharedDirect.
    if(resolved.share.source!=="network"&&resolved.share.kind==="file"&&!sharedDirect.value&&!unsupportedBrowserVideo(resolved.name))location.replace(sharedVisitor.value.url);
  }catch(error){
    const code=error instanceof Error?error.message:"";
    if(code.includes("password_required")||code.includes("password_invalid")){
      sharePasswordPrompt.value=true;
      shareAccessError.value=code.includes("password_invalid")?t("That password is incorrect. Passwords are case-sensitive."):"";
      return;
    }
    shareAccessBlocked.value=true;
    shareAccessError.value=code.includes("expired")?t("This share link has expired."):
      code.includes("exhausted")?t("This share link has reached its viewer limit."):
      code.includes("not_found")?t("This share link is no longer available."):
      code.includes("node_unreachable")?t("The sender’s node could not be reached."):
      t("LifeDrive could not open this share link.");
  }finally{sharePasswordBusy.value=false;traceStep("share_open",began);finishOpenTrace()}
}
// Unsupported shared videos stay on their share card until Download is chosen.
// Use the same direct-node download route as shared-folder entries.
async function downloadSharedFile(){
  const visitor=sharedVisitor.value;if(!visitor||sharedDownloadBusy.value)return;
  sharedDownloadBusy.value=true;shareAccessError.value="";
  try{
    const base=nodeUrl().replace(/\/$/,""),origin=isPublicShareGateway()?await shareDownloadOrigin():base;
    if(!origin||!visitor.url.startsWith(base+"/mm/"))throw new Error("lifedrive.share.node_unreachable");
    startSharedDownload(origin,{path:visitor.url.slice(base.length),name:visitor.name});
  }catch{shareAccessError.value=t("No public download address is available.")}
  finally{sharedDownloadBusy.value=false}
}
// Choosing and sending are two steps, as in the owner's upload modal: the files
// are listed first so the sender can see what they picked before it leaves.
function chooseLinkUploads(event:Event){
  const input=event.target as HTMLInputElement;
  if(!canChooseLinkFiles.value)return;
  const files=Array.from(input.files??[],file=>({file,relativePath:file.webkitRelativePath||file.name}));
  input.value="";
  if(files.length)queueLinkFiles(files);
}
function onLinkDragOver(event:DragEvent){
  if(!containsDraggedFiles(event)||!event.dataTransfer)return;
  event.preventDefault();
  linkDropActive.value=canChooseLinkFiles.value;
  event.dataTransfer.dropEffect=linkDropActive.value?"copy":"none";
}
function onLinkDragLeave(event:DragEvent){
  if(event.relatedTarget instanceof Node&&(event.currentTarget as HTMLElement).contains(event.relatedTarget))return;
  linkDropActive.value=false;
}
async function onLinkDrop(event:DragEvent){
  linkDropActive.value=false;
  const transfer=event.dataTransfer,visitor=sharedVisitor.value;
  if(!transfer||!containsDraggedFiles(event))return;
  event.preventDefault();
  if(!canChooseLinkFiles.value)return;
  linkDropReading.value=true;
  shareAccessError.value="";
  try{
    const {files,directories}=await collectDroppedFiles(transfer);
    if(!shareVisit.value||visitor!==sharedVisitor.value)return;
    if(!files.length&&!directories.length){shareAccessError.value=t("No readable files or folders were dropped.");return}
    queueLinkFiles(files);
  }catch{
    if(visitor===sharedVisitor.value)shareAccessError.value=t("The dropped items could not be prepared for upload.");
  }finally{linkDropReading.value=false}
}
function queueLinkFiles(files:DroppedFile[]){
  const visitor=sharedVisitor.value;
  if(visitor?.kind!=="upload")return;
  shareAccessError.value="";
  // Skip hidden entries inside folders, but allow an explicitly chosen standalone file.
  const chosen=files.filter(({relativePath})=>!relativePath.includes("/")||!relativePath.split("/").some(part=>part.startsWith(".")));
  if(!chosen.length){shareAccessError.value=t("That folder has no files to send.");return}
  // Validate the whole selection before adding any rows to the existing queue.
  const oversized=chosen.find(({file})=>file.size>visitor.maxBytes);
  if(oversized){
    shareAccessError.value=t("No files added. “{0}” exceeds the {1} limit per file.",oversized.relativePath,formatSize(visitor.maxBytes));
    return;
  }
  const key=(name:string,file:File)=>JSON.stringify([name,file.size,file.lastModified]);
  const seen=new Set(linkUploads.value.map(row=>key(row.name,row.file)));
  for(const {file,relativePath:name} of chosen){
    const id=key(name,file);
    if(seen.has(id))continue;
    seen.add(id);
    linkUploads.value.push({file:markRaw(file),name,dir:relativeParent(name),size:file.size,status:"ready",progress:0,detail:t("Ready to send")});
  }
  linkUploads.value.sort((a,b)=>a.name.localeCompare(b.name,undefined,{numeric:true}));
}
function signalBatch(batch:LinkBatch,action:"active"|"paused"|"finish"){
  return signalLinkBatch(activeShareToken.value,linkUploadPassword.value,batch.id,action);
}
async function finishLinkBatch(batch:LinkBatch){
  clearInterval(batch.heartbeat);
  linkBatch=null;
  if(batch.staged)await signalBatch(batch,"finish");
}
onBeforeUnmount(()=>{if(linkBatch)clearInterval(linkBatch.heartbeat)});
function removeLinkUpload(row:LinkUpload){
  const index=linkUploads.value.indexOf(row);if(index<0)return;
  if(row.saving)return;
  if(row.transferId){cancelUpload(row.transferId);if(row.controller)return}
  linkUploads.value.splice(index,1);
  if(!linkUploads.value.length){
    linkUploadPaused.value=false;
    if(linkBatch&&!linkUploadBusy.value)void finishLinkBatch(linkBatch);
  }
}
async function sendLinkUploads(){
  if(!canChooseLinkFiles.value)return;
  const visitor=sharedVisitor.value;
  shareAccessError.value="";
  // Pressing the button again is a retry, so failed rows become sendable first.
  for(const row of linkUploads.value)if(row.status==="failed"){row.status="ready";row.progress=0;row.detail=t("Ready to send")}
  if(!linkUploads.value.some(row=>row.status==="ready"))return;
  const batch:LinkBatch=linkBatch??{id:randomId(),sent:0,staged:false};
  linkBatch=batch;
  if(batch.staged)void signalBatch(batch,"active");
  linkUploadBusy.value=true;linkUploadPaused.value=false;
  // Each pass takes the next ready row. A row either leaves the list on success
  // or becomes "failed", so this always terminates.
  for(;;){
    if(linkUploadPaused.value||visitor!==sharedVisitor.value||!shareVisit.value)break;
    const row=linkUploads.value.find(entry=>entry.status==="ready");
    if(!row)break;
    row.status="sending";row.detail=t("Sending");row.progress=0;
    const controller=markRaw(new AbortController());row.controller=controller;
    const transfer:Transfer={id:`t_${randomId()}`,name:row.name,kind:fileKind(row.name,row.file.type),status:"active",progress:0,detail:t("Sending")};
    row.transferId=transfer.id;transfers.value.unshift(transfer);uploadControllers.set(transfer.id,controller);
    try{
      const stored=await uploadOverLink(row.file,activeShareToken.value,linkUploadPassword.value,(progress,sentBytes)=>{
        row.progress=progress;
        if(progress<100){
          row.saving=false;
          const sentSize=sentBytes<1_000_000?formatSize(sentBytes):`${(sentBytes/1_000_000).toLocaleString(language.value,{maximumFractionDigits:1})} ${t("MB")}`;
          row.detail=t("Sending · {0} of {1}",sentSize,formatSize(row.size));
        }
        updateTransfer(transfer.id,{progress,saving:row.saving,detail:row.detail});
      },controller.signal,{
        checkpoint:ticket=>updateTransfer(transfer.id,{cancellation:{...ticket}}),
        saving:()=>{controller.signal.throwIfAborted();row.saving=true;row.detail=t("Upload is complete. The server is saving the file.");updateTransfer(transfer.id,{saving:true,detail:row.detail})},
        retrying:(retry,maxRetries)=>{row.saving=false;row.detail=t("Retrying upload automatically. {0}",`${retry}/${maxRetries}`);updateTransfer(transfer.id,{saving:false,detail:row.detail})},
        disconnected:()=>{row.saving=false;row.detail=t("Connection lost. Retrying automatically…");updateTransfer(transfer.id,{saving:false,detail:row.detail})},
      },row.dir,batch.id);
      if(stored.storage_state==="staged"&&!batch.staged&&linkBatch===batch){
        batch.staged=true;
        batch.heartbeat=window.setInterval(()=>void signalBatch(batch,linkUploadBusy.value?"active":"paused"),60_000);
      }
      updateTransfer(transfer.id,{status:"complete",progress:100,saving:false,cancellation:undefined,detail:stored.held_for_owner?t("Sent as {0}. It is waiting for the owner to accept it.",stored.display_name):t("Sent as {0}.",stored.display_name)});
      batch.sent++;
      // The summary counts confirmed deliveries. Keep only unfinished files in the queue.
      const index=linkUploads.value.indexOf(row);if(index>=0)linkUploads.value.splice(index,1);
      if(visitor)visitor.viewersUsed=stored.uploads_used;
    }catch(error){
      if(controller.signal.aborted){
        await settleCancellation(transfer,error instanceof CancelledUpload?error.result:"cancelled");
        const index=linkUploads.value.indexOf(row);if(index>=0)linkUploads.value.splice(index,1);
        continue;
      }
      const code=error instanceof Error?error.message:"";
      row.status="failed";
      row.detail=code.includes("already_sent")?t("You have already sent a file with this name"):
        code.includes("too_large")?t("Too large for this link (max {0})", formatSize(sharedVisitor.value?.maxBytes??0)):
        code.includes("exhausted")?t("This link has reached its file limit"):
        code.includes("share.expired")?t("This link has expired"):
        code.includes("password")?t("This link no longer accepts this password"):
        `${t("LifeDrive could not accept this file")}${code?` (${code})`:""}`;
      updateTransfer(transfer.id,{status:"failed",saving:false,detail:row.detail});
      // Leave this file available for a later retry and keep sending the batch.
      // Only the sender's Pause button stops the remaining ready files.
    }finally{uploadControllers.delete(transfer.id);row.controller=undefined;row.saving=false}
  }
  // Keep the same batch across pauses and retries. Only release it once
  // every file is acknowledged or explicitly removed by the sender.
  if(linkBatch===batch){
    if(!linkUploads.value.length)await finishLinkBatch(batch);
    else if(batch.staged)void signalBatch(batch,"paused");
  }
  linkUploadBusy.value=false;
  if(visitor!==sharedVisitor.value||!shareVisit.value||linkUploadWaiting.value)return;
  linkUploadPaused.value=false;
  if(!batch.sent&&!linkUploadFailed.value)return;
  linkUploadResult.value={sent:batch.sent,failed:linkUploadFailed.value,staged:batch.staged};
  await nextTick();
  linkUploadDialog.value?.showModal();
}
// ---- Needs your approval---------------------------------------------------------
async function loadPendingDeliveries(){
  if(demoMode||authState.value!=="authenticated")return;
  try{pendingDeliveries.value=await listPendingDeliveries()}catch{/* the node will be asked again on the next refresh */}
}
// Accepting moves the file into the folder the link named. A link that has since
// been revoked leaves its deliveries with no destination, so the owner is asked
// where it should go rather than being offered an accept that cannot work.
async function acceptDelivery(delivery:PendingDelivery){
  if(pendingBusy.value)return;
  let destination=delivery.destination;
  if(!destination){
    const chosen=prompt(t("That upload link is gone. Which folder should this file go to?"),"/");
    if(!chosen)return;
    destination=chosen;
  }
  pendingBusy.value=delivery.pending_path;
  try{
    const accepted=await acceptPendingDelivery(delivery.pending_path,delivery.destination?"":destination);
    notify(t("Saved to {0}", accepted.destination_path));
    await Promise.all([loadPendingDeliveries(),syncFromLeither()]);
  }catch(error){
    const code=error instanceof Error?error.message:"";
    notify(code.includes("destination_unknown")?t("That upload link is gone. Choose a folder for this file."):code.includes("already_exists")?t("A file with that name is already in the folder. Rename or move it, then keep this one."):t("LifeDrive could not save that file."));
  }finally{pendingBusy.value=""}
}
// Keeps every delivery whose link still names a folder, one after another: the node commits each move
// separately. A delivery with no destination (its link is gone) or one the node refuses is left waiting,
// so the owner can still choose a folder for it or discard it.
async function approveAllDeliveries(){
  if(pendingBusy.value)return;
  const waiting=pendingDeliveries.value.filter(delivery=>delivery.destination);
  if(!waiting.length)return;
  let kept=0;
  for(const delivery of waiting){
    pendingBusy.value=delivery.pending_path;
    try{await acceptPendingDelivery(delivery.pending_path);kept++}catch{/* left waiting; counted below */}
  }
  pendingBusy.value="";
  await Promise.all([loadPendingDeliveries(),syncFromLeither()]);
  const left=pendingDeliveries.value.length;
  notify(left?t("Approved {0} files. {1} still need your attention.",kept,left):t("Approved {0} files.",kept));
}
async function rejectDelivery(delivery:PendingDelivery){
  if(pendingBusy.value||!confirm(t("Discard {0}? It is deleted rather than moved to the trash.", delivery.display_name)))return;
  pendingBusy.value=delivery.pending_path;
  try{await rejectPendingDelivery(delivery.pending_path);notify("Discarded.");await loadPendingDeliveries()}
  catch{notify(t("LifeDrive could not discard that file."))}
  finally{pendingBusy.value=""}
}
// ---- My devices -------------------------------------------------------------
// The node never deletes a device row: revoking one only marks it, and a browser
// session that times out is marked the same way, so every browser ever paired
// stays on this screen forever. A device that has just lost access still belongs
// in the list -- removing access has to visibly change something, and a session
// that expired this morning is the one the owner is asking about -- so keep it
// for a day, then drop it from the screen.
const formerDeviceGraceMs=24*60*60*1000;
function isFormerDevice(row:DeviceRow){
  if(row.state==="active")return false;
  // No timestamp means a row from before this field existed, which is old by
  // definition.
  const lost=row.revoked_at||row.expires_at;
  return !lost||Date.now()-lost*1000>formerDeviceGraceMs;
}
const currentDevices=computed(()=>devices.value.filter(row=>!isFormerDevice(row)));
async function loadDevices(){
  if(demoMode||!pairedBinding.value)return;
  const run=++devicesRun;devicesLoading.value=true;devicesError.value="";
  try{
    const listing=await householdCall<{devices?:DeviceRow[];pending?:PendingDevice[]}>("devices.list");
    if(run!==devicesRun)return;
    devices.value=[...(listing.devices??[])].sort((a,b)=>(a.added_at??0)-(b.added_at??0));pendingDevices.value=listing.pending??[];
    if(pairedBinding.value?.administrator){const household=await householdCall<{members?:MemberRow[]}>("household.members");if(run===devicesRun)members.value=household.members??[]}
  }catch(error){if(run===devicesRun)devicesError.value=error instanceof Error?error.message:t("Your devices could not be loaded.")}
  finally{if(run===devicesRun)devicesLoading.value=false}
}
// Runs one My devices operation, then reloads the list it changed. Removing
// this browser's own access ends its pairing here too.
async function manageDevice(op:string,values:Record<string,string>){
  if(deviceBusy.value)return;
  deviceBusy.value=true;devicesError.value="";
  try{
    await householdCall(op,values);
    if(op==="devices.revoke"&&values.device_id===pairedBinding.value?.device_id){await signOutOwner();return}
    if(op==="devices.rename"&&values.device_id===pairedBinding.value?.device_id&&ownerSession.value)ownerSession.value={...ownerSession.value,deviceLabel:values.label};
    await loadDevices();
  }catch(error){devicesError.value=error instanceof Error?error.message:t("The node refused this change.")}
  finally{deviceBusy.value=false}
}
function renameDevice(row:DeviceRow){const label=prompt(t("Device name"),row.label)?.trim();if(label&&label!==row.label)void manageDevice("devices.rename",{device_id:row.id,label})}
function approveDevice(row:PendingDevice){if(confirm(t("Does {0} show the match code {1}?", row.label, row.verification_code)))void manageDevice("devices.approve",{request_id:row.request_id,verification_code:row.verification_code})}
function removeDevice(row:DeviceRow){if(confirm(t("Remove access for {0}? Copies already downloaded stay on that device.", row.label)))void manageDevice("devices.revoke",{device_id:row.id})}
// Deletes the record of a device that already lost access. The node keeps that
// record otherwise, and it is the history, not the active devices, that fills
// the node's 256-device limit.
function forgetDevice(row:DeviceRow){if(confirm(t("Forget {0}? It already has no access; this only removes it from the list.", row.label)))void manageDevice("devices.forget",{device_id:row.id})}
// ---- Synced -----------------------------------------------------------------
// Grouped the way the phone groups them (SyncArchives.swift): every top-level
// folder is a device's backup root, and each folder below one is an app's
// archive; an earlier layout kept Photos and Files under the root's iOS folder.
// WeChat backups are viewed only in the phone apps; the web never lists or opens them.
function isWeChatArchivePath(path:string){return path.split("/").filter(Boolean)[1]==="WeChat"}
function isChatControlPath(path:string){return ["WeChat","LINE"].includes(path.split("/").filter(Boolean)[0]??"")}
const syncedApps=computed(()=>{
  const folders=syncedFolders.value.filter(object=>object.kind==="folder");
  const parent=(path:string)=>remoteParentPath(path),base=(path:string)=>path.slice(path.lastIndexOf("/")+1);
  const deviceRoots=new Set(folders.filter(folder=>parent(folder.path)==="/"&&!isChatControlPath(folder.path)).map(folder=>folder.path));
  const builtIn=SYNC_DIRECTORIES.map(([directory])=>directory);
  const grouped=new Map<string,SyncedArchive[]>(builtIn.map(directory=>[directory,[]]));
  for(const folder of folders){
    const directory=base(folder.path),up=parent(folder.path);
    // What is inside it, from the node: bytes held and when the newest file was committed.
    const held={size:Number(folder.tree_size)||0,modifiedAt:folder.tree_modified_at||""};
    if(deviceRoots.has(up)&&directory!=="iOS"&&directory!=="WeChat")grouped.set(directory,[...(grouped.get(directory)??[]),{path:folder.path,deviceRoot:up,legacy:false,...held}]);
    else if(builtIn.includes(directory)&&base(up)==="iOS"&&deviceRoots.has(parent(up)))grouped.set(directory,[...(grouped.get(directory)??[]),{path:folder.path,deviceRoot:parent(up),legacy:true,...held}]);
  }
  const rank=(directory:string)=>{const index=builtIn.indexOf(directory);return index<0?builtIn.length:index};
  return [...grouped].map(([directory,archives])=>({directory,name:SYNC_DIRECTORIES.find(([known])=>known===directory)?.[1]??directory,
    archives:[...archives].sort((a,b)=>a.deviceRoot===b.deviceRoot&&a.legacy!==b.legacy?(a.legacy?1:-1):a.path.localeCompare(b.path))}))
    .sort((a,b)=>rank(a.directory)-rank(b.directory)||a.name.localeCompare(b.name));
});
const syncedParent=computed(()=>syncedPath.value&&syncedPath.value!==syncedRoot.value?remoteParentPath(syncedPath.value):"");
function showSyncedApps(){syncedTab.value="apps";syncedPath.value="";syncedRoot.value="";syncedObjects.value=[];void loadSynced();void loadDevices()}
// A backup folder is named by the device that reported it as its sync folder
// (devices.set_sync_root); one no device has claimed keeps its folder name.
function syncedDeviceName(root:string){return devices.value.find(device=>device.sync_root===root)?.label||root.slice(root.lastIndexOf("/")+1)}
async function loadSynced(){
  if(demoMode||authState.value!=="authenticated")return;
  const run=++syncedRun;syncedLoading.value=true;syncedError.value="";
  try{
    const [listing,trash]=await Promise.all([listLeitherObjects("/",{recursive:true,foldersOnly:true,area:"backups",folderTotals:true}),listLeitherTrash("backups")]);
    if(run!==syncedRun)return;
    syncedFolders.value=listing.objects;backupTrash.value=trash;
    // A trashed item is read at its trash path, never whatever now holds its old name.
    void loadSyncedThumbnails(trash.map(object=>({...object,path:object.trash_path??object.path})),()=>run===syncedRun);
    if(listing.truncated)notify(t("Some backup folders could not be listed."),6500);
  }catch{if(run===syncedRun)syncedError.value=t("Your backups could not be loaded from LifeDrive.")}
  finally{if(run===syncedRun)syncedLoading.value=false}
}
function openSyncedArchive(path:string,title:string){syncedRoot.value=path;void openSynced(path,title)}
async function openSynced(path:string,title=syncedTitle.value){
  if(isChatControlPath(path)||isWeChatArchivePath(path)){showSyncedApps();return}
  const run=++syncedRun;syncedPath.value=path;syncedTitle.value=title;syncedObjects.value=[];syncedListing.value=true;syncedError.value="";
  try{
    const listing=await listLeitherObjects(path,{area:"backups"});
    if(run!==syncedRun||syncedPath.value!==path)return;
    syncedObjects.value=listing.objects.filter(object=>remoteParentPath(object.path)===path)
      .sort((a,b)=>Number(b.kind==="folder")-Number(a.kind==="folder")||a.display_name.localeCompare(b.display_name));
    if(listing.truncated)notify(t("This backup folder listing is incomplete because the node’s listing limit was reached."),6500);
  }catch{if(run===syncedRun)syncedError.value=t("This backup folder could not be loaded.")}
  finally{if(run===syncedRun)syncedListing.value=false}
}
// Photos and videos use the same node-generated derivatives as Files.
async function loadSyncedThumbnails(objects:RemoteObject[],current:()=>boolean){
  await awaitCovers(objects.filter(object=>!syncedThumbs.value[object.path]&&["image","video"].includes(remoteMediaKind(object))),
    object=>fileThumbnail(object,"backups"),(object,url)=>{
      if(completedImages.has(thumbnailKey(object,"backups"))){releaseObjectUrl(url);return}
      syncedThumbs.value[object.path]=url;
    },current);
}
// The page of a backup folder now on screen, in its display order. Only these covers are
// asked for, as in Files: a folder can hold thousands of files, and asking for all of them
// made the node work through the folder in name order while the page shown waited its turn.
function showSyncedPage(objects:RemoteObject[]){
  const run=++syncedPageRun;
  void loadSyncedThumbnails(objects,()=>run===syncedPageRun);
}
// A backup's cover, to show the moment its preview opens.
function backupPoster(object:RemoteObject|null){return object&&["image","video"].includes(remoteMediaKind(object))?syncedThumbs.value[object.path]??"":""}
async function openBackupObject(object:RemoteObject,direction=1){
  if(object.kind==="folder")return openSynced(object.path);
  backupPreview.value=object;releaseBackupPreviewUrl();previewError.value="";videoLoading.value=remoteMediaKind(object)==="video";modal.value="backupPreview";
  stopPreviewWork();
  const run=previewRun.value,current=()=>run===previewRun.value&&modal.value==="backupPreview"&&backupPreview.value?.path===object.path;
  if(unsupportedBrowserVideo(object.display_name,object.media_type)){
    videoLoading.value=false;previewError.value=t("This browser cannot play this media format. Download it instead.");
    return;
  }
  // With a cover the preview stays open on it, and a failed load is a notice.
  try{
    if(nodeConnection.value==="offline")void checkNode();
    const progress=remoteMediaKind(object)==="image"?beginMediaPreparation(current):undefined;
    const url=await displayContentUrl(object,"backups",remoteMediaKind(object)==="video",previewRead?.signal,progress);
    if(!current()){releaseObjectUrl(url);return}
    if(current()){backupPreviewUrl.value=url}else releaseObjectUrl(url)
  }catch{if(!current())return;videoLoading.value=false;previewError.value=backupPoster(object)?t("The full picture could not be loaded from LifeDrive."):t("This backup could not be opened.")}
  finally{if(current())mediaPreparing.value=false}
}
async function downloadBackup(object:RemoteObject){
  if(syncedBusy.value)return;
  syncedBusy.value=true;
  const task=object.kind==="folder"?startFolderTask():new AbortController(),signal=task.signal;
  try{
    if(object.kind==="folder"){
      const root=object.path,zip=new ZipBuilder();
      notify(t("Preparing {0}…",object.display_name),60000);
      const listing=await listLeitherObjects(root,{recursive:true,area:"backups"});
      signal.throwIfAborted();
      if(listing.truncated)throw new Error("Incomplete folder listing");
      zip.addDirectory(object.display_name,remoteDate(object.modified_at)||Date.now());
      for(const child of listing.objects.filter(child=>child.path.startsWith(root+"/"))){
        const name=`${object.display_name}/${child.path.slice(root.length+1)}`;
        if(child.kind==="folder")zip.addDirectory(name,remoteDate(child.modified_at)||Date.now());
        else await zip.addFile(name,await readFromLeither(child,"backups",signal),remoteDate(child.modified_at)||Date.now());
        signal.throwIfAborted();
      }
      saveBlob(zip.finish(),`${object.display_name}.zip`);
    }else if(relayFile()){
      const origin=await nodeHTTPSDownloadOrigin();if(!origin)throw new Error("lifedrive.download.unavailable");
      const file=await driveDownloadUrl(origin,[object.path],"backups");
      startNodeDownload(file.url,file.name);
      notify(t("{0} is downloading. Your browser shows its progress.",file.name),6500);return true;
    }else saveBlob(await readFromLeither(object,"backups",signal),object.display_name);
    notify(`${object.display_name} downloaded.`);return true;
  }catch(error){notify(signal.aborted?t("Download cancelled."):error instanceof ZipTooLarge?t("This folder is too large for one ZIP file. Download its subfolders separately."):t("The backup could not be read from LifeDrive."));return false}
  finally{syncedBusy.value=false;endFolderTask(task)}
}
function copyBackup(object:RemoteObject){openCopyTo([{source:"backups",object:{...object}}]);return true}
async function trashBackup(object:RemoteObject,confirmed=false){
  if(syncedBusy.value||(!confirmed&&!confirm(t("Move {0} to Backup trash?", object.display_name))))return;
  syncedBusy.value=true;
  try{await trashOnLeither(object.path,"backups");syncedObjects.value=syncedObjects.value.filter(candidate=>candidate.path!==object.path);syncedFolders.value=syncedFolders.value.filter(candidate=>candidate.path!==object.path&&!candidate.path.startsWith(object.path+"/"));backupTrash.value=await listLeitherTrash("backups");notify(t("{0} moved to Backup trash.", object.display_name));return true}
  catch{notify(t("The backup could not be moved to Backup trash."));return false}
  finally{syncedBusy.value=false}
}
// Removing one device's backup folder. Revoking a device deliberately leaves
// its copies behind -- they belong to the person, not to the phone that sent
// them -- so this is where they go, on the same trash-then-purge terms as any
// other delete.
// A whole device backup goes to the backup trash like any other backup item.
function deleteBackupFolder(archive:{path:string}){
  const folder=syncedFolders.value.find(object=>object.path===archive.path);
  if(!folder){notify(t("That backup folder is no longer listed. Refresh and try again."));return}
  void trashBackup(folder);
}
async function restoreBackup(object:RemoteObject){
  if(syncedBusy.value)return false;
  syncedBusy.value=true;
  try{const original=object.original_path||object.path;await restoreOnLeither(object.trash_path??"",remoteParentPath(original),object.display_name,"backups");backupTrash.value=backupTrash.value.filter(candidate=>candidate!==object);notify(`${object.display_name} restored.`);return true}
  catch{notify(t("The backup could not be restored."));return false}
  finally{syncedBusy.value=false}
}
async function purgeBackup(object:RemoteObject,confirmed=false){
  if(syncedBusy.value||(!confirmed&&!confirm(t("Permanently delete {0}? This cannot be undone.", object.display_name))))return false;
  syncedBusy.value=true;
  try{await purgeOnLeither(object.trash_path??"","backups");backupTrash.value=backupTrash.value.filter(candidate=>candidate!==object);notify(t("{0} permanently deleted.", object.display_name));return true}
  catch{notify(t("Permanent deletion failed; the item remains in Backup trash."));return false}
  finally{syncedBusy.value=false}
}
async function emptyBackupTrash(){
  if(syncedBusy.value||!backupTrash.value.length||!confirm(t("Permanently delete all {0} items in Backup trash?", backupTrash.value.length)))return;
  syncedBusy.value=true;
  const snapshot=[...backupTrash.value];let deleted=0;
  try{for(const object of snapshot){try{await purgeOnLeither(object.trash_path??"","backups");deleted++;backupTrash.value=backupTrash.value.filter(candidate=>candidate!==object)}catch{/* reported below */}}}
  finally{syncedBusy.value=false}
  notify(deleted===snapshot.length?t("Backup trash emptied."):t("{0} of {1} items permanently deleted.", deleted, snapshot.length));
}
// ---- Sharing ----------------------------------------------------------------
async function loadShares(){
  if(demoMode||authState.value!=="authenticated")return;
  sharesLoading.value=true;
  try{sharedLinks.value=(await listSharesOnLeither()).shares??[]}
  catch{notify(t("Your share links could not be loaded."))}
  finally{sharesLoading.value=false}
}
// The record's path is a location, not a name: an upload link into the drive
// root is just "/". Say what the link is and where it leads.
const requestLinks=computed(()=>sharedLinks.value.filter(share=>share.kind==="upload"));
const fileLinks=computed(()=>sharedLinks.value.filter(share=>share.kind!=="upload"));
function shortDate(value:string|number){const time=typeof value==="number"?value:Date.parse(value);return Number.isFinite(time)?new Date(time).toLocaleDateString(language.value,{month:"short",day:"numeric"}):String(value)}
function shareTitle(share:ShareRecordRemote){
  const name=share.path==="/"?(share.network_name??t("Files")):share.path.slice(share.path.lastIndexOf("/")+1);
  // Listed under "Request links", so a request link only needs its folder.
  return share.kind==="upload"?t("Into {0}", name):name;
}
async function copyShareLink(share:ShareRecordRemote){const link=shareLinkFor(share.token);if(!link)return notify(t("The node address is not ready. Reconnect to LifeDrive before creating or copying a share link."));try{await navigator.clipboard.writeText(link);notify(t("Link copied to clipboard."))}catch{notify(t("Copy the link manually: {0}", link),8000)}}
async function revokeShare(share:ShareRecordRemote){
  if(!confirm(t("Revoke the link to {0}? Anyone holding it can no longer open it.", share.path)))return;
  try{await revokeShareOnLeither(share.token);sharedLinks.value=sharedLinks.value.filter(candidate=>candidate.token!==share.token);notify(t("Link revoked."))}
  catch{notify(t("The link could not be revoked."))}
}
// A bounded bare CID, as the phone accepts: CIDv0, or base32/base58btc CIDv1.
function validCID(cid:string){
  const base58=/^[1-9A-HJ-NP-Za-km-z]+$/;
  if(cid.startsWith("Qm"))return cid.length===46&&base58.test(cid);
  if(cid.startsWith("b"))return cid.length>=10&&cid.length<=128&&/^[a-z2-7]+$/.test(cid.slice(1));
  if(cid.startsWith("z"))return cid.length>=10&&cid.length<=128&&base58.test(cid.slice(1));
  return false;
}
// Accept public browser links as well as the existing phone share and IPFS links.
function parseSharedLink(text:string):{token:string;node:string;cid:string;name:string}|null{
  try{
    let url=new URL(text.trim());
    if(url.protocol==="lifedrive:")url=new URL(`https://lepan.org/${url.host}${url.pathname}${url.search}`);
    if((url.protocol==="http:"||url.protocol==="https:")&&url.hostname==="drive.lepan.org"&&url.pathname==="/"&&!url.port&&!url.username&&!url.password){
      const token=url.hash.match(/^#share=([A-Za-z0-9_-]{22,64})$/)?.[1],node=url.searchParams.get("n")||"";
      return token&&isNodeId(node)?{token,node,cid:"",name:""}:null;
    }
    if(url.protocol!=="https:"||(url.hostname!=="lepan.org"&&url.hostname!=="ledrive.org"))return null;
    const [empty,kind,value,extra]=url.pathname.split("/");
    if(empty!==""||extra!==undefined||!value)return null;
    const node=url.searchParams.get("n")||"";
    if(kind==="share"&&isNodeId(node)&&/^[A-Za-z0-9_-]{22,64}$/.test(value))return{token:value,node,cid:"",name:""};
    if(kind==="ipfs"&&validCID(value)){const name=(url.searchParams.get("name")||value).slice(0,255);return{token:"",node,cid:value,name}}
  }catch{/* not a URL */}
  return null;
}
async function openReceivedLink(){
  if(receiveBusy.value)return;
  const link=parseSharedLink(receivedLinkText.value);
  receivedFile.value=null;receivePinned.value=false;receiveError.value="";receiveLiveUrl.value="";
  if(!link){receiveNeedsPassword.value=false;receiveError.value=t("Paste a LifeDrive share link, such as http://drive.lepan.org/?n=…#share=…");return}
  if(link.cid){receiveNeedsPassword.value=false;receivedFile.value={name:link.name,cid:link.cid};receiveSaveName.value=link.name;return}
  receiveBusy.value=true;
  try{
    const opened=await openShareOnNode(link.node,link.token,receivePassword.value);
    if(opened.share.source==="network"){
      receiveNeedsPassword.value=false;receiveLiveUrl.value=`http://drive.lepan.org/?n=${encodeURIComponent(link.node)}#share=${encodeURIComponent(link.token)}`;
      return;
    }
    if(!opened.content_id||!validCID(opened.content_id))throw new Error("lifedrive.share.cid_unavailable");
    receiveNeedsPassword.value=false;receivedFile.value={name:opened.name,cid:opened.content_id};receiveSaveName.value=opened.name;
  }catch(error){
    const code=error instanceof Error?error.message:"";
    receiveNeedsPassword.value=code.includes("password_required")||code.includes("password_invalid");
    receiveError.value=code.includes("password_invalid")?t("That password is incorrect. Passwords are case-sensitive."):
      code.includes("password_required")?"":
      code.includes("expired")?t("This share link has expired."):
      code.includes("exhausted")?t("This share link has reached its viewer limit."):
      code.includes("not_found")?t("This share link is no longer available."):
      code.includes("cid_unavailable")?t("The sender’s node did not provide this file’s IPFS CID, so it cannot be saved. The sender needs to update their node."):
      code.includes("node_unreachable")?t("The sender’s node could not be reached."):
      t("LifeDrive could not open this share link.");
  }finally{receiveBusy.value=false}
}
async function saveReceivedFile(){
  const file=receivedFile.value,name=receiveSaveName.value.trim();
  if(!file||!name||receiveBusy.value)return;
  receiveBusy.value=true;receiveError.value="";
  try{const result=await pinSharedFile(file.cid,name);if(result.pinned!==true)throw new Error(t("not pinned"));receivePinned.value=true;notify(t("{0} saved to Files.", name));void syncFromLeither()}
  catch{receiveError.value=t("Your node did not confirm that this file was saved.")}
  finally{receiveBusy.value=false}
}
// ---- Search inside files ----------------------------------------------------
// Reads text files from the drive and keeps those containing the query, as the
// phone's "Search file contents" does. Bounded to 20 MiB per file.
async function searchFileContents(){
  const run=++contentSearchRun;contentMatches.value=new Set();
  const q=query.value.trim().toLowerCase();
  if(!searchContents.value||!q||activeView.value!=="search"){contentSearching.value=false;return}
  await new Promise(resolve=>window.setTimeout(resolve,400));
  if(run!==contentSearchRun)return;
  contentSearching.value=true;
  try{
    for(const item of [...items.value]){
      if(run!==contentSearchRun)return;
      if(item.trashedAt||item.kind==="folder"||!isTextFile(item)||item.sizeBytes>20*1024*1024||!item.remoteId)continue;
      const remote=remoteObjects.value[item.remoteId];if(!remote)continue;
      try{
        const response=await fetchNodeFile(await fileContentUrl(remote));
        if(!response.ok)continue;
        const text=(await response.text()).toLowerCase();
        if(run!==contentSearchRun)return;
        if(text.includes(q))contentMatches.value=new Set([...contentMatches.value,item.id]);
      }catch{/* an unreadable file is simply not a match */}
    }
  }finally{if(run===contentSearchRun)contentSearching.value=false}
}
function submitSharePassword(){if(sharePasswordEntry.value&&!sharePasswordBusy.value)void resolveShare(sharePasswordEntry.value)}
let internalPasteTimer:ReturnType<typeof setTimeout>|undefined;
// Files pasted on the Files page (copied in Finder or Explorer, or a copied screenshot) upload to the open folder.
// Browsers name every pasted screenshot "image.png", so a second one met the first on the node
// and was refused only after it had been sent. A pasted file whose name the folder already uses
// gets the free name a pasted copy gets.
async function pasteFiles(e:ClipboardEvent){
  const editing=(e.target as HTMLElement)?.closest?.("input,textarea,select,[contenteditable=true]");
  const files=[...(e.clipboardData?.files??[])];
  if(editing||modal.value||activeView.value!=="files"||authState.value!=="authenticated"||!files.length)return;
  e.preventDefault();clearTimeout(internalPasteTimer);
  const parentPath=folderPath(currentFolder.value),parentId=folderId.value;
  let occupied:Set<string>;
  try{occupied=new Set(demoMode?items.value.filter(item=>item.parentId===parentId&&!item.trashedAt).map(item=>item.name):(await listLeitherObjects(parentPath)).objects.map(object=>object.display_name))}
  catch{notify(t("Paste could not be completed. Refresh the folder and try again."),5200);return}
  const named=files.map(file=>{const name=freeName(occupied,file.name,false);return name===file.name?file:new File([file],name,{type:file.type,lastModified:file.lastModified})});
  void runUploads(named.map(file=>({file,parentPath,parentId})));
}
function keydown(e:KeyboardEvent){
  const editing=(e.target as HTMLElement)?.closest?.("input,textarea,select,[contenteditable=true]");
  if(!editing&&!modal.value&&activeView.value==="files"&&(e.metaKey||e.ctrlKey)&&!e.altKey){
    if(e.key.toLowerCase()==="c"&&!window.getSelection()?.toString()&&(selectedItems.value.length||selected.value)){
      e.preventDefault();const chosen=selectedItems.value.length?[...selectedItems.value]:[selected.value!];
      copyEntries(chosen.map(item=>({source:"files",item:{...item}})));if(selectedItems.value.length)clearSelection();return;
    }
    // Not prevented, so the browser still fires its paste event: files on the system clipboard
    // (pasteFiles below) win over items copied inside LifeDrive. Safari fires no paste event
    // outside a text field, and there the in-app paste runs alone.
    if(e.key.toLowerCase()==="v"&&canPaste.value){clearTimeout(internalPasteTimer);internalPasteTimer=setTimeout(()=>void pasteClipboard());return}
  }

  if((e.metaKey||e.ctrlKey)&&e.key.toLowerCase()==="k"){e.preventDefault();go("search");nextTick(()=>searchInput.value?.focus())}
  if(modal.value==="preview"&&(e.key==="ArrowLeft"||e.key==="ArrowRight")){e.preventDefault();navigatePreview(e.key==="ArrowLeft"?-1:1)}
  if(modal.value==="backupPreview"&&(e.key==="ArrowLeft"||e.key==="ArrowRight")){e.preventDefault();navigateBackupPreview(e.key==="ArrowLeft"?-1:1)}
  if(e.key==="Escape"&&modal.value==="preview"&&selected.value){e.preventDefault();selected.value=null;menuId.value=null;return}
  // Closing a preview keeps what was ticked in it.
  if(e.key==="Escape"&&modal.value==="preview"){modal.value=null;menuId.value=null;return}
  if(e.key==="Escape"){modal.value=null;selected.value=null;menuId.value=null;filesContextMenu.value=null;addMenu.value=false;clearSelection()}
}
function nodeRecovered(){if(authState.value==="authenticated")refreshCurrentListing();retryPendingCancellations()}
function refreshCurrentListing(){
  void loadConversionFailures();
  if(activeView.value==="synced")void loadSynced();
  else if(activeView.value==="settings"){void loadStorageSettings();void loadDevices()}
  else if(activeView.value==="sharing"){void loadShares();void loadPendingDeliveries()}
  else if(activeView.value==="trash")void loadTrashListing();
  else if(activeView.value==="search")void loadSearchListing();
  else void syncFromLeither();
}
onMounted(()=>{
  addEventListener("lifedrive-node-recovered",nodeRecovered);
  addEventListener("lifedrive-content-reset",contentResetEvent);
  addEventListener("keydown",keydown);addEventListener("paste",pasteFiles);addEventListener("hashchange",openSharedItem);addEventListener("beforeunload",warnBeforeUnload);document.addEventListener("visibilitychange",pageShown);retryPendingCancellations();if(polledDownloads().length)scheduleDownloadPoll(3000);
  void openSharedItem();
  if(!shareVisit.value){void loadInstalledVersion();void loadOfficialVersion();void bootstrapOwner()}
});onBeforeUnmount(()=>{clearCompletedImages();stopPreviewWork();releaseBackupPreviewUrl();stopNodeConnection();removeEventListener("lifedrive-node-recovered",nodeRecovered);removeEventListener("lifedrive-content-reset",contentResetEvent);thumbnailRun++;contentSearchRun++;stopPairing();removeEventListener("keydown",keydown);removeEventListener("paste",pasteFiles);clearTimeout(internalPasteTimer);removeEventListener("hashchange",openSharedItem);removeEventListener("beforeunload",warnBeforeUnload);document.removeEventListener("visibilitychange",pageShown);clearTimeout(cancellationRetryTimer);clearTimeout(downloadPollTimer);if(toastTimer)clearTimeout(toastTimer);if(itemClickTimer)clearTimeout(itemClickTimer);releasePreviewUrl();for(const url of [...Object.values(thumbnailUrls.value),...Object.values(syncedThumbs.value)])releaseObjectUrl(url)});

// The lazily loaded views (src/views) draw with this app's state. Refs are unwrapped by the view's
// setup, so a template reads and writes them as it did here; plain `let` bindings go through accessors.
provide("lifedrive-app", {
  Files, Folder, LIFEDRIVE_APP_ID, Move, Search, Settings, accent, acceptDelivery, approveAllDeliveries, requestAutoApprove, folderTask, cancelFolderTask, activeProfile, activeTransfers,
  approveDevice, backupPoster, backupPreview, backupPreviewUrl, backupPreviewItems, navigateBackupPreview, syncedSortBy, syncedSortAscending, syncedPage, syncedPageSize, syncedSelecting, syncedSelected, toggleSyncedSelected, selectionMode, selectedIds, toggleSelection, backupTrash, batchDestinationUnchanged,
  batchMoveFolders, cancelUpload, chooseFiles, chooseProfileAvatar, clearCompleted, completeTransfers,
  connectionState, contentSearching, copyBackup, copyItem, copyFolders, copySubject, copyToDestination, openCopyTo, clipboardBusy, canSystemShare, copyCreatedShare, copyLink, copyRequestPassword, copyShareLink,
  copyUpdateCommand, createFolder, createRequestLink, createShareLink, createdShare,
  currentDevices, currentFolder, currentVersionLabel, deleteBackupFolder, deleteForever, demoMode, destination,
  deviceBusy, devices, devicesError, devicesLoading, download, downloadBackup, editName, emptyBackupTrash,
  emptyTrash, failedTransfers, fileBadge, fileIcon, fileInput, fileKind, fileLinks, fileVisualClass, filtersOpen,
  folderChoicesLoading, folderName, forgetDevice, formatSize, generateRequestPassword, generateSharePassword,
  itemLocation, items, keydown, kindFilter, language, loadPendingDeliveries, loadShares, loadSynced,
  localDateTime, manageDevice, mediaUnavailable, members, menuId, modal, modalItem, move, moveFolders, moveSelected,
  nav, navigatePreview, nodeId, nodeName, nodeUrl, notify, onDrop, onFileInput, onProfileAvatar, openBackupObject, openFolder,
  networkShareItem, openMove, openPreview, openReceivedLink, openRename, openRequestFiles, openShare, openSynced, openSyncedArchive,
  ownerMid, ownerSession, pairedBinding, pendingBusy, pendingDeliveries, pendingDevices, pendingFiles,
  mediaPreparing, mediaProgress, previewDetails, previewError, previewConvertible, convertToMp4, previewItems, previewLoading, previewPoster, previewRun,
  previewText, previewUrl, profile, profileAvatarDataUrl, profileAvatarError, profileBio, profileDisplayName,
  applyProfileCrop, profileCropSource, profileDraftInitials, profileFileInput, profileSaveError, profileSavePending, profileSaving, protectionFilter,
  purgeBackup, query, receiveLiveUrl, receiveBusy, receiveError, receiveNeedsPassword, receivePassword, receivePinned,
  receiveSaveName, receivedFile, receivedLinkText, ref, rejectDelivery, remoteKind, remoteMediaKind, removeDevice, removeTransfer,
  rename, renameDevice, requestBusy, requestFileSizeLimitMb, requestLinks, requestMaxMb, requestMaxUploads, requestPassword,
  requestSettingsValid, resetFilters, restore, restoreBackup, retry, revokeShare, saveProfile, saveReceivedFile,
  saveStorageLimit, saved, searchContents, searchItems, searchLoading, selected, selectedItems, serverUsedBytes,
  setKindFilter, shareItems, shareCreating, shareCopied, shareCreatedText, shareExpiresAt, shareExpiryDays, shareExpiryValid, shareItemLocation, shareLink, shareLinkFor, shareMaxDownloads, shareMaxDownloadsValid, sharePassword,
  sharePasswordEnabled, shareSettingsValid, shareTitle, sharesLoading, shortDate, showSyncedApps, signOutOwner,
  sortAscending, sortBy, storageBusy, storageError, storageLimitGb, storageRestartRequired, storageSaving,
  storageSettings, storageUsagePercent, syncedApps, syncedBusy, syncedDeviceName, syncedError, syncedFolders,
  syncedListing, syncedLoading, syncedObjects, syncedParent, syncedPath, syncedTab, syncedThumbs, syncedTitle, showSyncedPage, t,
  thumbnailUrls, systemShareCreated, toggleSharePassword, trashBackup, trashFromPreview, trashInFlight, trashItems, trashThumbs, trashViewMode, updateManifest, upload,
  uploadRunning, usedBytes, videoLoading, viewMode, unsupportedBrowserVideo,
});
</script>

<template>
  <!-- A share link renders the shared item and nothing else. It must never fall
       through to the app shell: a visitor has no device identity, and the drive
       is not theirs to browse. There is no dismiss control -- a visitor has
       nowhere to go, and offering one only lands them on the pairing gate. -->
  <div v-if="shareVisit&&sharedDirect" class="share-direct">
    <video v-if="sharedDirect==='video'" :src="sharedVisitor?.url" controls autoplay playsinline @loadstart="directMediaLoading=true" @waiting="directMediaLoading=true" @canplay="directMediaLoading=false" @playing="directMediaLoading=false" @error="directMediaLoading=false"></video>
    <SharedImage v-else-if="sharedDirect==='image'&&sharedVisitor" :key="activeShareToken" :token="activeShareToken" :password="linkUploadPassword" :name="sharedVisitor.name" :url="sharedVisitor.url"/>
    <img v-else-if="sharedDirect==='image'" :src="sharedVisitor?.url" :alt="sharedVisitor?.name"/>
    <audio v-else :src="sharedVisitor?.url" controls autoplay @loadstart="directMediaLoading=true" @waiting="directMediaLoading=true" @canplay="directMediaLoading=false" @playing="directMediaLoading=false" @error="directMediaLoading=false"></audio>
    <VideoLoadingSpinner v-if="sharedDirect==='video'&&directMediaLoading&&!sharedVisitor?.url"/>
    <MediaDownloadProgress v-if="sharedDirect==='audio'&&directMediaLoading" :value="1"/>
  </div>
  <div v-else-if="shareVisit" class="owner-auth-shell" @dragover="onLinkDragOver" @dragleave="onLinkDragLeave" @drop="onLinkDrop">
    <div class="modal-backdrop">
      <section class="modal-card small-modal" :class="{'live-share-card':sharedVisitor?.source==='network'||sharedVisitor?.kind==='folder'}">
        <div class="modal-header"><div><p v-if="!(sharedVisitor&&sharedVisitor.kind==='upload'&&!shareAccessBlocked)" class="eyebrow">{{ t("SHARED ITEM") }}</p><h2><template v-if="sharedVisitor&&sharedVisitor.kind==='upload'&&!shareAccessBlocked">{{ t("Target folder:") }} </template>{{shareAccessBlocked?shareAccessError:(sharedVisitor?sharedVisitor.name:t("Opening shared item"))}}</h2></div></div>
        <template v-if="shareAccessBlocked">
          <p class="share-intro">{{shareAccessError}}</p>
        </template>
        <template v-else-if="sharePasswordPrompt">
          <p class="share-intro">{{ t("This shared item is password protected. Ask whoever sent the link for its password.") }}</p>
          <label class="field-label">{{ t("Password") }}<input v-model="sharePasswordEntry" type="password" autofocus autocomplete="off" @keydown.enter="submitSharePassword"/></label>
          <p v-if="shareAccessError" class="owner-auth-error" role="alert">{{shareAccessError}}</p>
          <div class="modal-footer">
            <button class="primary-button" :disabled="!sharePasswordEntry||sharePasswordBusy" @click="submitSharePassword">{{sharePasswordBusy?t("Checking…"):t("Unlock")}}</button>
          </div>
        </template>
        <template v-else-if="sharedVisitor?.kind==='upload'&&directUploadPage">
          <p class="field-help">{{ t("Uploads go directly to the sender’s node over HTTP. Enter the share password again there.") }}</p>
          <div class="modal-footer">
            <a class="primary-button" :href="directUploadPage" referrerpolicy="no-referrer">{{ t("Open the sender’s upload page") }}</a>
          </div>
        </template>
        <template v-else-if="sharedVisitor&&sharedVisitor.kind==='upload'">
          <p class="field-help">{{ t("Up to {0} per file · {1} of {2} files left · expires {3}", formatSize(sharedVisitor.maxBytes), sharedVisitor.maxViewers-sharedVisitor.viewersUsed, sharedVisitor.maxViewers, formatShareExpiry(sharedVisitor.expiresAt)) }}</p>
          <div v-if="!linkUploadBusy" class="link-drop-zone" :class="{active:linkDropActive}" role="status">
            <Upload :size="20" aria-hidden="true"/>
            {{linkDropReading?t("Preparing uploads…"):t("Drop files or folders here")}}
          </div>
          <p v-if="shareAccessError" class="owner-auth-error link-upload-error" role="alert">{{shareAccessError}}</p>
          <p v-if="linkUploads.length" class="field-help">{{t("{0} waiting · {1} failed",linkUploadWaiting,linkUploadFailed)}}<span v-if="linkUploadPaused"> · {{t("Paused. Retry to continue; completed files are skipped.")}}</span></p>
          <div v-if="linkUploads.length" class="link-upload-list" aria-live="polite">
            <div v-for="entry in visibleLinkUploads" :key="`${entry.name}-${entry.file.lastModified}-${entry.size}`" class="link-upload-file" :class="entry.status">
              <div>
                <strong>{{entry.name}}</strong>
                <small>{{entry.status==='sending'?entry.detail:`${formatSize(entry.size)} · ${entry.detail}`}}</small>
                <span v-if="entry.status==='sending'" class="storage-track"><span :style="{width:`${entry.progress}%`}"></span></span>
              </div>
              <button v-if="!entry.saving" class="text-button" :aria-label="t(&quot;Cancel {0}&quot;, entry.name)" @click="removeLinkUpload(entry)">{{ t("Cancel") }}</button>
            </div>
          </div>
          <p v-if="linkUploads.length>visibleLinkUploads.length" class="field-help">{{t("Showing the next {0} of {1} remaining files",visibleLinkUploads.length,linkUploads.length)}}</p>
          <div v-for="transfer in pendingLinkCancellations" :key="transfer.id" class="link-upload-file">
            <div><strong>{{transfer.name}}</strong><small>{{transfer.detail}}</small></div>
            <button class="text-button" @click="cancelUpload(transfer.id)">{{ t("Cancel") }}</button>
          </div>
          <input ref="linkUploadInput" class="visually-hidden" type="file" multiple :disabled="!canChooseLinkFiles" @change="chooseLinkUploads"/>
          <input ref="linkFolderInput" class="visually-hidden" type="file" webkitdirectory multiple :disabled="!canChooseLinkFiles" @change="chooseLinkUploads"/>
          <div class="modal-footer">
            <button v-if="linkUploadBusy" class="secondary-button" :disabled="linkUploadPaused" @click="linkUploadPaused=true">{{t("Pause after this file")}}</button>
            <button :class="linkUploadPending?'secondary-button':'primary-button'" :disabled="!canChooseLinkFiles" @click="linkUploadInput?.click()">{{linkUploads.length?t("Add files"):t("Choose files")}}</button>
            <button class="secondary-button" :disabled="!canChooseLinkFiles" @click="linkFolderInput?.click()">{{ t("Choose folder") }}</button>
            <button v-if="linkUploadPending" class="primary-button" :disabled="!canChooseLinkFiles" @click="sendLinkUploads"><Upload :size="17"/>{{linkUploadBusy?t("Sending…"):linkUploadRetry?t("Try again ({0})", linkUploadPending):t("Upload {0} file{1}", linkUploadPending, linkUploadPending===1?'':'s')}}</button>
          </div>
          <dialog v-if="linkUploadResult" ref="linkUploadDialog" class="modal-card small-modal link-upload-result"
            aria-labelledby="link-result-title" aria-describedby="link-result-message" @cancel.prevent @close="linkUploadResult=null">
            <div class="modal-header"><h2 id="link-result-title">{{linkUploadResult.failed?t("Upload incomplete"):t("Upload complete")}}</h2></div>
            <p id="link-result-message" class="share-intro">{{linkUploadResult.failed
              ?t("{0} files delivered · {1} failed. You can retry the failed files.",linkUploadResult.sent,linkUploadResult.failed)
              :linkUploadResult.staged?t("{0} file{1} received. The server will finish processing in the background. You can close this page.",linkUploadResult.sent,linkUploadResult.sent===1?"":"s")
              :t("{0} file{1} uploaded to LifeDrive.",linkUploadResult.sent,linkUploadResult.sent===1?"":"s")}}</p>
            <form method="dialog" class="modal-footer"><button class="primary-button" autofocus>{{t("OK")}}</button></form>
          </dialog>
        </template>
        <template v-else-if="sharedVisitor&&sharedVisitor.source==='network'">
          <LiveNetworkShare :key="activeShareToken" :token="activeShareToken" :password="linkUploadPassword" :name="sharedVisitor.name" :folder="sharedVisitor.kind==='folder'"/>
        </template>
        <template v-else-if="sharedVisitor?.kind==='folder'">
          <SharedFolder :key="activeShareToken" :token="activeShareToken" :password="linkUploadPassword" :name="sharedVisitor.name" :url="sharedVisitor.url"/>
        </template>
        <template v-else-if="sharedVisitor">
          <p v-if="unsupportedBrowserVideo(sharedVisitor.name)" class="share-intro">{{ t("This browser cannot play this media format. Download it instead.") }}</p>
          <p v-else class="share-intro">{{ t("Shared from LifeDrive. This link works in any browser and does not require an account.") }}</p>
          <p v-if="shareAccessError" class="capacity-error" role="alert">{{shareAccessError}}</p>
          <p class="field-help">{{ sharedVisitor.maxViewers&&sharedVisitor.expiresAt?t("Opened by {0} of {1} browsers · expires {2}", sharedVisitor.viewersUsed, sharedVisitor.maxViewers, formatShareExpiry(sharedVisitor.expiresAt)):[sharedVisitor.maxViewers?t("{0} of {1} opens", sharedVisitor.viewersUsed, sharedVisitor.maxViewers):t("Unlimited opens"), sharedVisitor.expiresAt?t("Expires {0}", formatShareExpiry(sharedVisitor.expiresAt)):t("Never expires")].join(" · ") }}</p>
          <div class="modal-footer">
            <!-- A folder browses in place: the node's directory index is a page to
                 navigate, and the back button returns here. A file still opens in
                 its own tab so the share card survives the download. -->
            <button v-if="unsupportedBrowserVideo(sharedVisitor.name)" class="primary-button" :disabled="sharedDownloadBusy" @click="downloadSharedFile"><Download :size="18"/>{{t("Download file")}}</button>
            <a v-else class="primary-button" :href="sharedVisitor.url" :target="sharedVisitor.kind==='folder'?'_self':'_blank'" rel="noopener">{{sharedVisitor.kind==='folder'?t("Browse folder"):t("Open file")}}</a>
          </div>
        </template>
        <template v-else>
          <p class="share-intro">{{ t("Opening this shared item…") }}</p>
        </template>
      </section>
    </div>
    <Transition name="toast"><div v-if="toast" class="toast-message"><Check :size="20"/>{{toast}}</div></Transition>
  </div>
  <div v-else-if="authState!=='authenticated'" class="owner-auth-shell">
    <section class="owner-auth-card" :aria-labelledby="authState==='checking'||pairingStored?'owner-auth-title':'owner-auth-brand'">
      <div class="owner-auth-brand"><span class="brand-mark"><img :src="brandIcon" alt="" width="34" height="34" /></span><strong id="owner-auth-brand">{{ t("Inoku") }}</strong><select class="language-choice" :aria-label="t(&quot;Language&quot;)" :value="language" @change="setLanguage(($event.target as HTMLSelectElement).value)"><option v-for="option in languageOptions" :key="option.value" :value="option.value">{{ option.label }}</option></select></div>
      <template v-if="authState==='checking'">
        <RefreshCw class="preview-spinner owner-auth-spinner" :size="30"/>
        <h1 id="owner-auth-title">{{ t("Opening your LifeDrive…") }}</h1>
        <p>{{ t("LifeDrive is checking this browser’s pairing with your node.") }}</p>
      </template>
      <div v-else class="owner-auth-device">
        <!-- The phone is the only way in. The browser holds no identity of the
             owner's: the phone approves this browser's own removable pairing. -->
        <template v-if="pairingStored">
          <span class="owner-auth-shield"><ShieldCheck :size="29"/></span>
          <p class="eyebrow">{{ t("YOUR LIFEDRIVE") }}</p><h1 id="owner-auth-title">{{ t("Reconnect to your drive") }}</h1>
          <p>{{ t("This browser is still paired. Reconnect when your node is available.") }}</p>
          <p v-if="authError" class="owner-auth-error" role="alert">{{authError}}</p>
          <button class="primary-button owner-auth-submit" type="button" :disabled="authBusy" @click="reopenPairing"><RefreshCw :size="17" :class="{'preview-spinner':authBusy}"/>{{authBusy?t("Connecting…"):t("Try reconnecting")}}</button>
          <button class="owner-auth-secondary" type="button" :disabled="authBusy" @click="pairingStored=false;authError=''">{{ t("Pair this browser again") }}</button>
        </template>
        <form v-else @submit.prevent="startPairing">
          <template v-if="showPairNodeInput">
            <label class="field-label">{{ t("Node ID") }}<small class="field-help">{{ t("Copy the node ID from Settings on your phone.") }}</small><input v-model="pairNodeId" autocomplete="off" autocapitalize="none" :spellcheck="false" required :disabled="authBusy||pairCodeReady"/></label>
          </template>
          <label class="field-label">{{ t("This browser’s name") }}<input v-model="pairLabel" maxlength="80" autocomplete="off" required :disabled="authBusy||pairCodeReady"/></label>
          <canvas v-show="pairCodeReady" ref="pairCanvas" class="qr-login-code" width="232" height="232" role="img" :aria-label="t(&quot;Scan this pairing code with LifeDrive on your phone&quot;)"></canvas>
          <p v-if="authError" class="owner-auth-error" role="alert">{{authError}}</p>
          <p v-else-if="pairStatus" class="field-help" role="status">{{pairStatus}}</p>
          <button class="primary-button owner-auth-submit" type="submit" :disabled="authBusy||!pairLabel.trim()"><RefreshCw v-if="authBusy" class="preview-spinner" :size="17"/><Camera v-else :size="17"/>{{authBusy?t("Preparing code…"):pairCodeReady?t("Show a new code"):t("Show the code")}}</button>
        </form>
        <small>{{ t("On your phone: Settings → My devices → Pair a browser. This browser stays paired when you close or reopen it, until seven days without use. Remove it from My devices on your phone at any time.") }}</small>
      </div>
    </section>
  </div>
  <div v-else class="app-shell" @click="closeFloatingMenus">
    <aside class="sidebar" :class="{'sidebar-open':mobileMenu}">
      <div class="brand-row"><button class="brand-mark" :aria-label="t(&quot;Inoku home&quot;)" @click="goHome"><img :src="brandIcon" alt="" width="34" height="34" /></button><button class="brand-name" @click="goHome">{{ t("Inoku") }}</button><button class="icon-button sidebar-close" :aria-label="t(&quot;Close menu&quot;)" @click="mobileMenu=false"><X :size="20"/></button></div>
      <nav class="primary-nav" :aria-label="t(&quot;Primary navigation&quot;)"><button v-for="n in nav" :key="n.id" class="nav-item" :class="{active:activeView===n.id}" @click="n.id==='files'&&activeView==='files'?goHome():go(n.id)"><component :is="n.icon" :size="19"/><span>{{n.label}}</span><span v-if="n.badge" class="nav-badge">{{n.badge}}</span></button></nav>
      <div class="sidebar-spacer"></div><section v-if="storageSettings" class="storage-card"><div class="storage-title"><span>{{ t("Storage") }}</span><span>{{ Math.round(storageUsagePercent) }}%</span></div><div class="storage-track"><span :style="{width:`${storageUsagePercent}%`}"></span></div></section>
      <div v-if="currentVersionLabel" class="sidebar-version">v{{currentVersionLabel}}</div>
    </aside><div v-if="mobileMenu" class="sidebar-scrim" @click="mobileMenu=false"></div>
    <main class="main-shell">
      <header class="topbar"><button class="icon-button mobile-menu" :aria-label="t(&quot;Open menu&quot;)" @click="mobileMenu=true"><Menu :size="21"/></button><label class="global-search"><Search :size="18"/><input ref="searchInput" v-model="query" type="search" :placeholder="t(&quot;Search your drive&quot;)" :aria-label="t(&quot;Search your drive&quot;)" @focus="activeView='search'"/><kbd>⌘ K</kbd></label><div class="topbar-actions"><button v-if="updateAvailable" class="update-available-button" :aria-label="t(&quot;Update available&quot;)" @click="modal='update'"><ArrowUpFromLine :size="16"/><span>{{ t("Update available") }}</span></button><select class="topbar-language" :aria-label="t(&quot;Language&quot;)" :value="language" :disabled="transfers.some(item => item.status === 'active')" @change="setLanguage(($event.target as HTMLSelectElement).value)"><option v-for="option in languageOptions" :key="option.value" :value="option.value">{{ option.label }}</option></select><button class="avatar avatar-button" :class="{'avatar-has-image':ownerAvatarDataUrl}" :aria-label="t(&quot;Open profile&quot;)" @click="openProfile"><img v-if="ownerAvatarDataUrl" :src="ownerAvatarDataUrl" alt=""/><template v-else>{{ownerInitials}}</template></button></div></header>
      <div v-if="connectionState==='offline'" class="offline-bar" role="status">{{ t("Offline") }}</div>
      <div class="content-scroll">
        <section v-if="activeView==='files'" class="page page-files" @contextmenu="openFilesContextMenu" @dragenter.prevent="onDriveDragEnter" @dragover.prevent="onDriveDragOver" @dragleave="onDriveDragLeave" @drop.prevent="onDriveDrop">
          <div v-if="filesContextMenu" class="item-action-menu" role="menu" :style="{position:'fixed',left:`${filesContextMenu.x}px`,top:`${filesContextMenu.y}px`}" @click.stop="filesContextMenu=null"><button :disabled="!canPaste||clipboardBusy||uploadRunning" @click="pasteClipboard()">{{t("Paste")}}</button></div>
          <details v-if="recovered.length" class="search-filter-panel"><summary>{{ t("Saved on this browser · {0} local copies", recovered.length) }}</summary><p>{{ t("These files were preserved when the drive changed. Download a copy to keep it or upload it again.") }}</p><button v-for="item in recovered" :key="item.id" class="text-button" @click="download(item)">{{ t("{0} · Download", item.name) }}</button></details>
          <div v-if="driveDropActive" class="drive-drop-overlay"><span><Upload :size="38"/></span><strong>{{ t("Drop to upload to {0}", currentFolder?.name??t("Files")) }}</strong><p>{{ t("Files upload immediately. Folder structure is preserved.") }}</p></div>
          <div class="files-topbar"><div class="files-title"><div><p class="eyebrow">{{ t("MY DRIVE") }}</p><h1>{{currentFolder?.name??t("Files")}}</h1></div><button class="local-save-status" @click="modal='info'"><ShieldCheck :size="16"/><span>{{storageStatusLabel}}</span><ChevronRight :size="14"/></button></div><div class="welcome-actions"><div class="add-action-wrap" @click.stop><button class="primary-button" @click="addMenu=!addMenu"><Plus :size="18"/>{{ t("Add") }}<ChevronDown :size="15"/></button><div v-if="addMenu" class="add-menu"><button @click="openUpload"><Upload :size="17"/>{{ t("Upload files") }}</button><button @click="modal='folder';addMenu=false"><Folder :size="17"/>{{ t("New folder") }}</button><button @click="openRequestFiles(currentFolder)"><Link2 :size="17"/>{{ t("Request files here") }}</button></div></div></div></div>
          <div ref="filesHeading" class="browser-heading compact-browser-heading" tabindex="-1"><div class="breadcrumbs"><button :aria-current="crumbs.length?undefined:'page'" @click="folderId=null">{{ t("Files") }}</button><template v-for="(c,index) in crumbs" :key="c.id"><ChevronRight :size="16"/><button :aria-current="index===crumbs.length-1?'page':undefined" @click="folderId=c.id">{{c.name}}</button></template><span class="folder-count">{{ t("{0} item{1}", folderItems.length, folderItems.length===1?'':'s') }}</span></div><div class="browser-tools"><button v-if="canPaste" class="select-mode-button" :disabled="clipboardBusy||uploadRunning" @click="pasteClipboard()">{{clipboardBusy?t("Pasting…"):t("Paste")}}</button><button class="icon-button" :disabled="folderLoading" :aria-label="t(&quot;Refresh this folder&quot;)" :title="t(&quot;Refresh&quot;)" @click="syncFromLeither()"><RefreshCw :size="16" :class="{'preview-spinner':folderLoading}"/></button><button class="select-mode-button" :class="{active:selectionMode}" @click="selectionMode?clearSelection():beginSelection()">{{selectionMode?t("Cancel"):t("Select")}}</button><label class="sort-control"><SlidersHorizontal :size="16"/><select v-model="sortBy" :aria-label="t(&quot;Sort files&quot;)"><option value="Recently modified">{{ t("Modified date") }}</option><option value="Original date">{{ t("Date") }}</option><option value="Name">{{ t("Name") }}</option><option value="Size">{{ t("Size") }}</option><option value="Type">{{ t("Type") }}</option></select></label><button class="icon-button" :aria-label="sortAscending?t(&quot;Sort ascending&quot;):t(&quot;Sort descending&quot;)" :title="sortAscending?t(&quot;Ascending&quot;):t(&quot;Descending&quot;)" @click="sortAscending=!sortAscending"><ArrowUpNarrowWide v-if="sortAscending" :size="16"/><ArrowDownWideNarrow v-else :size="16"/></button><div class="view-toggle"><button :aria-label="t(&quot;Grid view&quot;)" :class="{active:viewMode==='grid'}" @click="viewMode='grid'"><Grid2X2 :size="17"/></button><button :aria-label="t(&quot;List view&quot;)" :class="{active:viewMode==='list'}" @click="viewMode='list'"><LayoutList :size="18"/></button></div></div></div>
          <FilePagination v-if="folderItems.length>25" :page="filePage" :page-size="filePageSize" :total="folderItems.length" @page="changeFilePage" @page-size="changeFilePageSize"/>
          <div v-if="selectionMode" class="selection-toolbar"><strong>{{ t("{0} selected", selectedItems.length) }}</strong><span></span><button @click="selectFolder"><ListChecks :size="16"/>{{folderSelected?t("Deselect all"):t("Select all")}}</button><button @click="selectPage"><Check :size="16"/>{{pageSelected?t("Deselect page"):t("Select page")}}</button><button :disabled="!selectedItems.length||batchDownloadRunning||shareCreating" @click="openSelectedShare"><Link2 :size="16"/>{{ t("Share") }}</button><button :disabled="!selectedItems.length||batchDownloadRunning" @click="downloadSelected"><Download :size="16"/>{{ batchDownloadRunning?t("Downloading…"):t("Download") }}</button><button :disabled="!selectedItems.length||batchDownloadRunning" @click="openBatchMove"><Move :size="16"/>{{ t("Move") }}</button><button :disabled="!selectedItems.length||batchDownloadRunning" @click="copySelected"><Copy :size="16"/>{{ t("Copy to") }}</button><button class="selection-delete" :disabled="!selectedItems.length||batchDownloadRunning" @click="trashSelected"><Trash2 :size="16"/>{{ t("Move to Trash") }}</button></div>
          <div v-if="folderItems.length&&viewMode==='grid'" class="file-grid"><FileGridCard v-for="item in pagedFolderItems" :key="item.id" :data-item-id="item.id"
              :name="item.name" :kind="item.kind" :mime-type="item.mimeType" :accent="item.accent"
              :thumbnail="thumbnailUrls[item.id]" :detail="item.size + ' · ' + (item.protected ? item.modified : t('Pending'))"
              :selecting="selectionMode" :selected="selectionMode ? selectedIds.has(item.id) : selected?.id===item.id" decorative-fallback
              @click="handleItemClick(item)" @contextmenu.prevent.stop="filesContextMenu=null;menuId=item.id"
              @dblclick.stop="handleItemDoubleClick(item)" @keydown.enter="handleItemActivate(item)"
              @select="toggleSelection(item)" @menu="menuId=menuId===item.id?null:item.id">
              <template #menu><div v-if="!selectionMode&&menuId===item.id" class="item-action-menu card-action-menu" role="menu" @click.stop="menuId=null"><button @click="openShare(item)"><Link2 :size="16"/>{{ t("Share") }}</button><button v-if="item.kind==='folder'" @click="openRequestFiles(item)"><Upload :size="16"/>{{ t("Request files") }}</button><button v-if="item.kind!=='folder'" @click="download(item)">{{ t("Download") }}</button><button v-else-if="!demoMode" @click="menuId=null;downloadFolder(item)">{{ t("Download") }}</button><button @click="openRename(item)">{{ t("Rename") }}</button><button @click="openMove(item)"><Move :size="16"/>{{ t("Move") }}</button><button @click="copyItem(item)"><Copy :size="16"/>{{ t("Copy to") }}</button><button v-if="item.kind==='folder'&&canPaste" :disabled="clipboardBusy||uploadRunning" @click="pasteClipboard(item)">{{t("Paste")}}</button><button @click="showDetails(item)"><Info :size="16"/>{{ t("Details") }}</button><button class="danger-menu-item" @click="trashItem(item)"><Trash2 :size="16"/>{{ t("Move to Trash") }}</button></div></template>
              <template #status><span class="status-dot" :class="item.protected?'protected':'pending'"></span></template>
            </FileGridCard></div>
          <div v-else-if="folderItems.length" class="file-list"><div class="file-list-head"><span>{{ t("Name") }}</span><span>{{ t("Modified") }}</span><span>{{ t("Size") }}</span><span>{{ t("Status") }}</span></div><div v-for="item in pagedFolderItems" :key="item.id" :data-item-id="item.id" class="file-row file-row-functional" :class="{selected:selectionMode&&selectedIds.has(item.id)}"><button class="row-main-button" :aria-pressed="selectionMode?selectedIds.has(item.id):undefined" @click="handleItemClick(item)" @contextmenu.prevent.stop="filesContextMenu=null;menuId=item.id" @dblclick.stop="handleItemDoubleClick(item)" @keydown.enter="handleItemActivate(item)"><span class="row-name"><span v-if="selectionMode" class="selection-check inline" :class="{checked:selectedIds.has(item.id)}" @click.stop="toggleSelection(item)" @dblclick.stop><Check v-if="selectedIds.has(item.id)" :size="13"/></span><span class="row-icon" :class="[item.accent,fileVisualClass(item.name,item.kind,item.mimeType)]" :data-file-badge="fileBadge(item.name,item.kind,item.mimeType)"><img v-if="thumbnailUrls[item.id]" class="row-thumbnail" :src="thumbnailUrls[item.id]" :alt="item.name"/><component v-else :is="fileIcon(item.name,item.kind,item.mimeType)" :size="28"/><span v-if="['video','audio'].includes(item.kind)" class="media-cover-play compact"><Play :size="10" fill="currentColor"/></span></span><strong>{{item.name}}</strong></span><span>{{item.modified}}</span><span>{{item.size}}</span><span class="row-status">{{item.protected?t("Protected"):t("Pending")}}</span></button><button v-if="!selectionMode" class="icon-button row-more" :aria-label="t(&quot;More actions for {0}&quot;, item.name)" @click.stop="menuId=menuId===item.id?null:item.id"><MoreHorizontal :size="18"/></button><div v-if="!selectionMode&&menuId===item.id" class="item-action-menu list-menu" @click.stop="menuId=null"><button @click="openShare(item)"><Link2 :size="16"/>{{ t("Share") }}</button><button v-if="item.kind==='folder'" @click="openRequestFiles(item)"><Upload :size="16"/>{{ t("Request files") }}</button><button v-if="item.kind!=='folder'" @click="download(item)">{{ t("Download") }}</button><button v-else-if="!demoMode" @click="menuId=null;downloadFolder(item)">{{ t("Download") }}</button><button @click="openRename(item)">{{ t("Rename") }}</button><button @click="openMove(item)">{{ t("Move") }}</button><button @click="copyItem(item)">{{ t("Copy to") }}</button><button v-if="item.kind==='folder'&&canPaste" :disabled="clipboardBusy||uploadRunning" @click="pasteClipboard(item)">{{t("Paste")}}</button><button @click="showDetails(item)"><Info :size="16"/>{{ t("Details") }}</button><button class="danger-menu-item" @click="trashItem(item)">{{ t("Move to Trash") }}</button></div></div></div>
          <div v-else-if="folderLoading" class="empty-state roomy-empty" role="status"><RefreshCw :size="25" class="preview-spinner"/><p>{{ t("Loading this folder…") }}</p></div>
          <div v-else-if="folderLoadError" class="empty-state roomy-empty" role="status"><p>{{folderLoadError}}</p><button class="secondary-button" @click="syncFromLeither()">{{ t("Try again") }}</button></div>
          <div v-else class="empty-state roomy-empty"><span><Folder :size="25"/></span><h3>{{ t("This folder is empty") }}</h3><p>{{ t("Upload a file or create a folder.") }}</p><button class="primary-button" @click="openUpload"><Upload :size="17"/>{{ t("Upload files") }}</button></div>
          <FilePagination v-if="folderItems.length>25" :page="filePage" :page-size="filePageSize" :total="folderItems.length" @page="changeFilePage" @page-size="changeFilePageSize"/>
        </section>
        <SearchView v-else-if="activeView==='search'"/>
        <TransfersView v-else-if="activeView==='transfers'"/>
        <SyncedView v-else-if="activeView==='synced'"/>
        <SharingView v-else-if="activeView==='sharing'"/>
        <TrashView v-else-if="activeView==='trash'"/>
        <SettingsView v-else-if="activeView==='settings'"/>
        <!-- Kept alive so an open network drive and folder survive a visit to another view; max 1
             unmounts the old copy when choosing Network again remounts it at the drive list. -->
        <KeepAlive :max="1"><NetworkDrives v-if="activeView==='network'" :key="networkVisit" :track="trackDownload" @notify="notify" @copy="copyNetworkItems" @share="openNetworkShare"/></KeepAlive>
      </div>
    </main>
    <Teleport v-if="selected" :to="modal==='preview'?'.preview-modal':'body'" :disabled="modal!=='preview'">
    <aside id="file-details" class="details-drawer" :aria-label="t(&quot;File details&quot;)"><div class="drawer-header"><span>{{ t("Details") }}</span><button class="icon-button" :aria-label="t(&quot;Close details&quot;)" @click="selected=null"><X :size="19"/></button></div><div class="detail-preview" :class="[selected.accent,fileVisualClass(selected.name,selected.kind,selected.mimeType)]" :data-file-badge="fileBadge(selected.name,selected.kind,selected.mimeType)"><img v-if="thumbnailUrls[selected.id]" :src="thumbnailUrls[selected.id]" :alt="selected.name"/><component v-else :is="fileIcon(selected.name,selected.kind,selected.mimeType)" :size="68"/><span v-if="['video','audio'].includes(selected.kind)" class="media-cover-play large"><Play :size="25" fill="currentColor"/></span></div><div class="drawer-body"><div class="detail-title"><component :is="fileIcon(selected.name,selected.kind,selected.mimeType)" :size="22"/><h2>{{selected.name}}</h2></div><p>{{selected.detail}}</p><div class="drawer-actions"><button v-if="selected.kind==='folder'" @click="openFolder(selected)"><Folder :size="17"/>{{ t("Open") }}</button><button v-else @click="modal==='preview'?selected=null:openPreview(selected)"><Play :size="17"/>{{ t("Preview") }}</button><button v-if="selected.kind!=='folder'" @click="download(selected)"><Download :size="17"/>{{ t("Download") }}</button><button @click="openShare(selected)"><Link2 :size="17"/>{{ t("Share") }}</button><button :aria-label="t(&quot;More file actions&quot;)" @click.stop="menuId=menuId===selected.id?null:selected.id"><MoreHorizontal :size="17"/></button></div><div v-if="menuId===selected.id" class="drawer-action-list" @click.stop="menuId=null"><button @click="openRename(selected)">{{ t("Rename") }}</button><button @click="openMove(selected)">{{ t("Move") }}</button><button @click="copyItem(selected)">{{ t("Copy to") }}</button><button class="danger-menu-item" @click="trashItem(selected)">{{ t("Move to Trash") }}</button></div><dl><div><dt>{{ t("Kind") }}</dt><dd>{{t(selected.kind)}}</dd></div><div><dt>{{ t("Size") }}</dt><dd>{{selected.size}}</dd></div><div><dt>{{ t("Modified") }}</dt><dd>{{selected.modified}}</dd></div><div><dt>{{ t("Location") }}</dt><dd>{{itemLocation(selected)}}</dd></div></dl><button class="advanced-button" @click="modal='info'">{{ t("Advanced details") }}<ChevronDown :size="15"/></button></div></aside>
    </Teleport>

    <Modals v-if="modal"/>
    <div v-if="appUpdated" class="app-updated-notice" role="alert"><RefreshCw :size="18" aria-hidden="true"/><span>{{ t("LifeDrive was updated.") }}</span><button type="button" class="primary-button" @click="reloadPage">{{ t("Reload") }}</button></div>
    <div v-if="conversionReport" class="modal-backdrop"><section class="modal-card small-modal" role="alertdialog"><div class="modal-header"><h2>{{ t("Convert to MP4") }}</h2></div><p>{{ t("Your node could not convert {0} to MP4.",conversionReport.name) }}</p><p class="field-help" style="white-space:pre-wrap">{{ t(conversionReport.error) }}</p><div class="modal-footer"><button class="primary-button" @click="dismissConversionReport(conversionReport)">{{ t("OK") }}</button></div></section></div>
    <Transition name="toast"><div v-if="toast||folderTask" class="toast-message"><Check :size="20"/>{{toast}}<button v-if="folderTask" class="toast-cancel" :aria-label="t('Cancel')" :title="t('Cancel')" @click="cancelFolderTask"><X :size="18" aria-hidden="true"/></button></div></Transition>
    <nav class="mobile-bottom-nav"><button v-for="n in nav" :key="n.id" :class="{active:activeView===n.id}" @click="n.id==='files'&&activeView==='files'?goHome():go(n.id)"><component :is="n.icon" :size="19"/><span>{{n.label}}</span></button></nav>
  </div>
</template>
