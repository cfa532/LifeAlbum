<script setup lang="ts">
import { t, language, languageOptions, setLanguage } from "./i18n";
import { computed, markRaw, nextTick, onBeforeUnmount, onMounted, ref, shallowReactive, watch } from "vue";
import {
  ArchiveRestore, ArrowDownWideNarrow, ArrowLeft, ArrowRight, ArrowUpFromLine, ArrowUpNarrowWide, Camera, Check, ChevronDown, ChevronRight, CircleHelp,
  Clock3, Copy, Download, Ellipsis, File as FileIcon, FileArchive, FileAudio, FileCode2, FileImage,
  FileSpreadsheet, FileText, FileType2, FileVideo, Files, Folder, FolderOpen, Grid2X2, Info, LayoutList, Link2,
  Layers, Menu, MoreHorizontal, Move, Pause, Play, Plus, RefreshCw, Search, Settings, Share2,
  Presentation, ShieldCheck, SlidersHorizontal, Trash2, Upload, Wifi, X,
} from "lucide-vue-next";
import { deleteFileBlob, getFileBlob, LIFEDRIVE_APP_ID, loadDriveState, putFileBlob, saveDriveState } from "./driveStorage";
import { forgetHousehold, isNodeId, linkedNodeId, needsPlainHTTP, nodeUrl } from "./leitherRuntime";
import { CancelledUpload, confirmUploadCancellation, type UploadCancellationTicket, type UploadCancellationResult, fetchNodeFile, copyBackupToFiles, copyOnLeither, createShareOnLeither, fileContentUrl, uploadOverLink, openShare as resolveShareToken, openShareOnNode, shareContentUrl, createFolderOnLeither, getLeitherHealth, getOwnerProfile, getStorageSettings, LEITHER_NODE_URL, listLeitherObjects, searchLeither, listLeitherTrash, listSharesOnLeither, moveOnLeither, pinSharedFile, purgeOnLeither, readFromLeither, restoreOnLeither, revokeShareOnLeither, setOwnerProfile, setStorageMax, trashOnLeither, videoPoster, type RemoteObject, type ShareRecordRemote, type StorageArea, type StorageSettings, uploadProfileAvatar, uploadToLeither, randomId, listPendingDeliveries, acceptPendingDelivery, rejectPendingDelivery, type PendingDelivery } from "./leitherClient";
import { beginBrowserPairing, finishBrowserPairing, forgetHouseholdDevice, householdBinding, householdCall, loadHousehold, HouseholdSessionEnded, householdGeneration, householdScope, ContentChanged, startNodeConnection, type HouseholdBinding } from "./householdClient";
import { finishOpenTrace, traceStep } from "./openTrace";
import { defaultBrowserName } from "./browserName";
import { checkNode, nodeConnection, stopNodeConnection } from "./nodeConnection";
import QRCode from "qrcode";
import FilePagination from "./FilePagination.vue";
import brandIcon from "./assets/ledrive-icon.png?inline";

type View = "files" | "search" | "synced" | "transfers" | "sharing" | "trash" | "settings";
type Kind = "folder" | "image" | "audio" | "video" | "pdf" | "file";
type Modal = "folder" | "upload" | "rename" | "move" | "batchMove" | "share" | "requestFiles" | "shareAccess" | "backupPreview" | "update" | "help" | "profile" | "info" | "preview" | null;
type Item = { id:string; name:string; kind:Kind; parentId:string|null; sizeBytes:number; size:string; modified:string; modifiedAt:number; detail:string; accent:string; protected:boolean; trashedAt?:number|null; originalParentId?:string|null; blobId?:string; mimeType?:string; remoteId?:string; trashPath?:string; demo?:boolean };
type Transfer = { id:string; name:string; detail:string; progress:number; status:"active"|"paused"|"failed"|"complete"|"cancelling"; kind:Kind; itemId?:string; saving?:boolean; cancellation?:UploadCancellationTicket };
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
const initialTransfers=(saved?.transfers??seedTransfers).filter(transfer=>!legacyDemoTransfers.has(transfer.id)).map(transfer=>transfer.status==="active"||transfer.status==="paused"?{...transfer,status:"failed" as const,detail:t("Interrupted before completion")}:transfer);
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
const requestMaxMb=ref(100), requestMaxUploads=ref(5), requestPassword=ref(""), requestBusy=ref(false);
// My devices, as the phone shows it: this user's devices, requests waiting for
// approval, and for an administrator the people on this node.
type DeviceRow={id:string;label:string;platform:string;state:string;last_seen?:number;manage_devices?:boolean;added_at?:number;revoked_at?:number;expires_at?:number;sync_root?:string};
type PendingDevice={request_id:string;label:string;verification_code:string};
type MemberRow={user_id:string;display_name:string;state:string;administrator?:boolean};
const devices=ref<DeviceRow[]>([]),pendingDevices=ref<PendingDevice[]>([]),members=ref<MemberRow[]>([]),devicesLoading=ref(false),deviceBusy=ref(false),devicesError=ref("");
let devicesRun=0,invitePollTimer:number|undefined;
// Synced: the backups this user's devices wrote, grouped by app as the phone
// groups them, and their own trash.
type SyncedArchive={path:string;deviceRoot:string;legacy:boolean;size:number;modifiedAt:string};
const SYNC_DIRECTORIES:[string,string][]=[["Photos",t("Photos")],["Files",t("iOS Files")]];
const syncedTab=ref<"apps"|"trash">("apps"),syncedFolders=ref<RemoteObject[]>([]),backupTrash=ref<RemoteObject[]>([]),syncedLoading=ref(false),syncedError=ref(""),syncedBusy=ref(false);
const syncedRoot=ref(""),syncedPath=ref(""),syncedTitle=ref(""),syncedObjects=ref<RemoteObject[]>([]),syncedListing=ref(false);
// Covers for backup files, by path, drawn the way Files draws its own.
const syncedThumbs=ref<Record<string,string>>({});
const backupPreview=ref<RemoteObject|null>(null),backupPreviewUrl=ref("");
let syncedRun=0;
// Sharing: links this user published, and a file someone else shared that can
// be kept on this node.
const sharedLinks=ref<ShareRecordRemote[]>([]),sharesLoading=ref(false);
const receivedLinkText=ref(""),receivedFile=ref<{name:string;cid:string}|null>(null),receivePassword=ref(""),receiveNeedsPassword=ref(false),receiveBusy=ref(false),receiveError=ref(""),receiveSaveName=ref(""),receivePinned=ref(false);
// Searching inside text files, as the phone does, reading them from the drive.
const searchContents=ref(false),contentMatches=ref<Set<string>>(new Set()),contentSearching=ref(false);
let contentSearchRun=0;
// Pairing this browser: it draws a code the phone scans and approves, then
// polls until that approval arrives. See householdClient.ts.
const pairLabel=ref(defaultBrowserName()),pairCanvas=ref<HTMLCanvasElement|null>(null),pairCodeReady=ref(false),pairStatus=ref("");
let pairingRun=0,pairPollTimer:number|undefined;
const ownerMid=ref("");
const storageSettings=ref<StorageSettings|null>(null),storageLimitGb=ref(""),storageBusy=ref(false),storageSaving=ref(false),storageError=ref(""),storageRestartRequired=ref(false);
const profile=ref<UserProfile|null>(demoMode&&ownerSession.value?profiles.value[ownerSession.value.uid]??null:null),profileSaving=ref(false),profileSavePending=ref(false),profileSaveError=ref("");

const activeView=ref<View>("files"), folderId=ref<string|null>(null), viewMode=ref<"grid"|"list">("grid"), sortBy=ref("Recently modified"), sortAscending=ref(false);
const requestedFilePage=ref(1), filePageSize=ref(50), filesHeading=ref<HTMLElement|null>(null);
const folderLoading=ref(false), folderLoadError=ref(""), searchLoading=ref(false), folderChoicesLoading=ref(false);
let folderListingRun=0, searchListingRun=0, folderChoicesRun=0, trashListingRun=0;
const query=ref(""), kindFilter=ref<"all"|Kind>("all"), protectionFilter=ref("all"), filtersOpen=ref(false), selected=ref<Item|null>(null);
const menuId=ref<string|null>(null), transferMenuId=ref<string|null>(null), addMenu=ref(false), modal=ref<Modal>(null), modalItemId=ref<string|null>(null);
const selectionMode=ref(false), selectedIds=ref<Set<string>>(new Set());
const folderName=ref(""), editName=ref(""), destination=ref("root"), pendingFiles=ref<File[]>([]), uploadRunning=ref(false), shareLink=ref(""), toast=ref(""), mobileMenu=ref(false);
const shareExpiresAt=ref(""), shareMaxDownloads=ref(10), sharePasswordEnabled=ref(false), sharePassword=ref(""), shareCreatedToken=ref("");
const shareCreating=ref(false);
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
type LinkUpload={file:File;name:string;size:number;status:"ready"|"sending"|"failed";progress:number;detail:string;controller?:AbortController;saving?:boolean;transferId?:string};
const linkUploads=ref<LinkUpload[]>([]), linkUploadBusy=ref(false);
// A share link is a visitor surface, not a way into the drive. This flag selects
// the share-only view, so the owner's app shell is never rendered behind it.
const shareVisit=ref(isShareRequest());
const sharedVisitor=ref<{name:string;kind:string;url:string;expiresAt:string;viewersUsed:number;maxViewers:number;maxBytes:number}|null>(null);
// A shared video, picture or recording opens as the file itself, filling the
// page. It is not a navigation to the file's URL because Chrome downloads a
// QuickTime file it is sent to, though a media element plays it.
const sharedDirect=computed(()=>{
  const visitor=sharedVisitor.value;
  if(!visitor||visitor.kind!=="file")return null;
  const kind=fileKind(visitor.name);
  return kind==="video"||kind==="image"||kind==="audio"?kind:null;
});
const installedServerVersion=ref(""), installedManifest=ref<UpdateManifest|null>(null), updateManifest=ref<UpdateManifest|null>(null);
const profileDisplayName=ref(""), profileBio=ref(""), profileAvatarDataUrl=ref(""), profileAvatarFile=ref<File|null>(null), profileAvatarError=ref("");
const profileFileInput=ref<HTMLInputElement|null>(null);
const driveDropActive=ref(false);let driveDragDepth=0;
const fileInput=ref<HTMLInputElement|null>(null), linkUploadInput=ref<HTMLInputElement|null>(null), searchInput=ref<HTMLInputElement|null>(null), thumbnailUrls=ref<Record<string,string>>({}), thumbnailSources:Record<string,string>={},previewUrl=ref(""), previewText=ref<string|null>(null), previewLoading=ref(false), previewError=ref(""), videoLoading=ref(false); let toastTimer:number|undefined, itemClickTimer:number|undefined, thumbnailRun=0;
const previewRun=ref(0);
let previewPreload:AbortController|undefined,previewPreloadStarted=false;
// At most the current file and the next two originals; blobs are reused by the
// actual viewer, including video, rather than relying on the HTTP range cache.
const previewCache=new Map<string,Blob>();
type PreviewSource={key:string;load:(signal:AbortSignal)=>Promise<Blob|null>};

const nav=computed(()=>[
  {id:"files" as View,label:t("Files"),icon:Files},{id:"search" as View,label:t("Search"),icon:Search},{id:"synced" as View,label:t("Synced"),icon:Layers},
  {id:"transfers" as View,label:t("Transfers"),icon:ArrowUpFromLine,badge:transfers.value.filter(t=>t.status==="active").length||undefined},
  // Files sent over request links wait on the Sharing page.
  {id:"sharing" as View,label:t("Sharing"),icon:Share2,badge:pendingDeliveries.value.length||undefined},
  {id:"trash" as View,label:t("Trash"),icon:Trash2},{id:"settings" as View,label:t("Settings"),icon:Settings},
]);
const currentFolder=computed(()=>folderId.value?items.value.find(i=>i.id===folderId.value)??null:null);
const crumbs=computed(()=>{const out:Item[]=[];let cur=currentFolder.value;while(cur){out.unshift(cur);cur=cur.parentId?items.value.find(i=>i.id===cur?.parentId)??null:null}return out});
// One direction for every key, as the phone apps sort: ascending comparison
// per key with a name tiebreak, flipped whole by the toolbar's arrow toggle.
function sorted(values:Item[]){const ascending=(a:Item,b:Item)=>sortBy.value==="Name"?a.name.localeCompare(b.name):sortBy.value==="Size"?(a.sizeBytes-b.sizeBytes||a.name.localeCompare(b.name)):sortBy.value==="Type"?(a.kind.localeCompare(b.kind)||a.name.localeCompare(b.name)):(a.modifiedAt-b.modifiedAt||a.name.localeCompare(b.name));return [...values].sort((a,b)=>sortAscending.value?ascending(a,b):-ascending(a,b))}
const folderItems=computed(()=>sorted(items.value.filter(i=>!i.trashedAt&&i.parentId===folderId.value)));
// Keep the full folder for counts and batch actions; only render the current page.
const filePageCount=computed(()=>Math.max(1,Math.ceil(folderItems.value.length/filePageSize.value)));
const filePage=computed(()=>Math.min(requestedFilePage.value,filePageCount.value));
const pagedFolderItems=computed(()=>folderItems.value.slice((filePage.value-1)*filePageSize.value,filePage.value*filePageSize.value));
const pageSelected=computed(()=>pagedFolderItems.value.length>0&&pagedFolderItems.value.every(item=>selectedIds.value.has(item.id)));
const selectedItems=computed(()=>folderItems.value.filter(item=>selectedIds.value.has(item.id)));
const indexedSearch=ref<{query:string;ids:Set<string>}|null>(null);
const searchItems=computed(()=>{const q=query.value.trim().toLowerCase();return sorted(items.value.filter(i=>!i.trashedAt&&(!indexedSearch.value||indexedSearch.value.query!==q||searchContents.value||!i.remoteId||indexedSearch.value.ids.has(i.remoteId))&&(kindFilter.value==="all"||i.kind===kindFilter.value)&&(protectionFilter.value==="all"||(protectionFilter.value==="protected")===i.protected)&&(!q||i.name.toLowerCase().includes(q)||i.detail.toLowerCase().includes(q)||contentMatches.value.has(i.id))))});
const trashItems=computed(()=>sorted(items.value.filter(i=>i.trashedAt&&!items.value.find(p=>p.id===i.parentId)?.trashedAt)));
const thumbnailItems=computed(()=>activeView.value==="files"?pagedFolderItems.value:activeView.value==="search"?searchItems.value:[]);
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
const driveUsagePercent=computed(()=>storageSettings.value?.storage_max_bytes?Math.min(100,usedBytes.value/storageSettings.value.storage_max_bytes*100):0);
const activeTransfers=computed(()=>transfers.value.filter(t=>t.status==="active"||t.status==="paused"||t.status==="cancelling")), failedTransfers=computed(()=>transfers.value.filter(t=>t.status==="failed")), completeTransfers=computed(()=>transfers.value.filter(t=>t.status==="complete"));
// The node this browser is bound to. Not LEITHER_NODE_URL: that is the origin
// the page was served from, which for the shared client is the machine hosting
// it rather than anybody's drive. useNode resolves the real one at pairing.
const nodeId=ref("");
const connectionLabel=computed(()=>connectionState.value==="connected"?t("LifeDrive connected"):connectionState.value==="connecting"?t("Connecting…"):t("Local cache"));
const storageStatusLabel=computed(()=>connectionState.value==="connected"?t("Stored on LifeDrive"):t("Saved locally"));
const currentVersionLabel=computed(()=>installedManifest.value?.version||installedServerVersion.value||"");
const updateAvailable=computed(()=>Boolean(currentVersionLabel.value&&updateManifest.value?.version&&currentVersionLabel.value!==updateManifest.value.version));
const createdShare=computed(()=>shares.value.find(share=>share.token===shareCreatedToken.value)??null);
// Failed rows count as pending: otherwise a failure emptied the queue, the send
// button disappeared, and the sender was dropped back to "Choose files" with no
// way to retry the file they had already picked.
const linkUploadPending=computed(()=>linkUploads.value.filter(entry=>entry.status==="ready"||entry.status==="failed").length);
const linkUploadRetry=computed(()=>linkUploadPending.value>0&&!linkUploads.value.some(entry=>entry.status==="ready"));
const requestSettingsValid=computed(()=>Number.isInteger(requestMaxUploads.value)&&requestMaxUploads.value>0&&requestMaxUploads.value<=1000&&Number(requestMaxMb.value)>0&&Number(requestMaxMb.value)<=2048&&Date.parse(shareExpiresAt.value)>Date.now()&&requestPassword.value.length>=4&&requestPassword.value.length<=64);
const shareSettingsValid=computed(()=>Number.isInteger(shareMaxDownloads.value)&&shareMaxDownloads.value>0&&shareMaxDownloads.value<=10000&&Date.parse(shareExpiresAt.value)>Date.now()&&(!sharePasswordEnabled.value||(sharePassword.value.length>=4&&sharePassword.value.length<=64)));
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
watch(()=>thumbnailItems.value.map(item=>`${item.id}:${item.kind}:${item.remoteId??""}:${thumbnailSource(item)}`).join("|"),refreshThumbnails,{immediate:true});
watch(modal,(next,previous)=>{
  if(next!=="preview"&&next!=="backupPreview")videoLoading.value=false;
  if(previous!==next&&(previous==="preview"||previous==="backupPreview")){
    stopPreviewWork();
    if(previous==="preview")releasePreviewUrl();else releaseBackupPreviewUrl();
  }
},{flush:"sync"});
watch(authState,state=>{if(state!=="authenticated"){stopPreviewWork();previewCache.clear()}},{flush:"sync"});
watch(folderId,()=>clearSelection());
watch([query,searchContents,activeView],()=>void searchFileContents());
watch([query,searchContents],()=>{if(activeView.value==="search")void loadSearchListing()});
watch([activeView,folderId],([view],[previousView])=>{
  if(view==="search"&&view!==previousView)void loadSearchListing();
  if(view==="trash"&&view!==previousView)void loadTrashListing();
  if(view==="files")void syncFromLeither();
});
watch(modal,value=>{if(value==="move"||value==="batchMove")void loadFolderChoices()});
function closeFloatingMenus(){menuId.value=null;transferMenuId.value=null;addMenu.value=false}
function clearSelection(){selectionMode.value=false;selectedIds.value=new Set()}
function go(view:View){activeView.value=view;selected.value=null;if(view!=="files")clearSelection();closeFloatingMenus();mobileMenu.value=false;if(view==="settings"){void loadStorageSettings();void loadDevices()}if(view==="synced")showSyncedApps();if(view==="sharing"){void loadShares();void loadPendingDeliveries()}}
function goHome(){clearSelection();requestedFilePage.value=1;folderId.value=null;go("files")}
type FileVisual="folder"|"image"|"audio"|"video"|"pdf"|"word"|"sheet"|"presentation"|"archive"|"text"|"code"|"file";
function extensionOf(name:string){const dot=name.lastIndexOf(".");return dot>=0?name.slice(dot+1).toLowerCase():""}
function fileVisual(name:string,kind:Kind,mimeType=""):FileVisual{
  const extension=extensionOf(name),mime=mimeType.toLowerCase();
  if(kind==="folder")return"folder";if(kind==="image")return"image";if(kind==="audio")return"audio";if(kind==="video")return"video";
  if(kind==="pdf"||extension==="pdf"||mime==="application/pdf")return"pdf";
  if(["doc","docx","docm","dot","dotx","odt","rtf"].includes(extension)||mime.includes("wordprocessingml")||mime.includes("msword"))return"word";
  if(["xls","xlsx","xlsm","ods","csv"].includes(extension)||mime.includes("spreadsheetml")||mime.includes("ms-excel"))return"sheet";
  if(["ppt","pptx","pptm","odp","key"].includes(extension)||mime.includes("presentationml")||mime.includes("ms-powerpoint"))return"presentation";
  if(["zip","rar","7z","tar","gz","bz2","xz"].includes(extension)||mime.includes("zip")||mime.includes("compressed"))return"archive";
  if(["txt","md","markdown","log"].includes(extension)||mime.startsWith("text/plain"))return"text";
  if(["json","xml","yaml","yml","html","css","js","jsx","ts","tsx","py","go","swift","kt","java","c","cpp","h"].includes(extension))return"code";
  return"file";
}
function fileIcon(name:string,kind:Kind,mimeType=""){
  const visual=fileVisual(name,kind,mimeType);
  return visual==="folder"?FolderOpen:visual==="image"?FileImage:visual==="audio"?FileAudio:visual==="video"?FileVideo:visual==="pdf"?FileText:visual==="word"?FileType2:visual==="sheet"?FileSpreadsheet:visual==="presentation"?Presentation:visual==="archive"?FileArchive:visual==="code"?FileCode2:visual==="text"?FileText:FileIcon;
}
function fileBadge(name:string,kind:Kind,mimeType=""){const visual=fileVisual(name,kind,mimeType);return visual==="pdf"?t("PDF"):visual==="word"?t("DOC"):visual==="sheet"?t("XLS"):visual==="presentation"?t("PPT"):visual==="archive"?t("ZIP"):visual==="text"?t("TXT"):visual==="code"?"</>":""}
function fileVisualClass(name:string,kind:Kind,mimeType=""){return`file-visual-${fileVisual(name,kind,mimeType)}`}
function accent(kind:Kind){return kind==="folder"?"folder-new":kind==="image"?"memory-garden":kind==="audio"?"memory-audio":"memory-document"}
function formatSize(n:number){if(!n)return"0 B";const u=["B",t("KB"),t("MB"),t("GB"),t("TB"),t("PB")],x=Math.min(Math.floor(Math.log(n)/Math.log(1024)),u.length-1),v=n/1024**x;return`${v>=10||!x?v.toFixed(0):v.toFixed(1)} ${u[x]}`}
// Takes a name and MIME type rather than a File so a shared item, which arrives
// as a name only, is classified the same way as an upload.
function fileKind(name:string,type=""):Kind{
  const extension=name.toLowerCase().split(".").pop()??"";
  if(type.startsWith("image/")||["jpg","jpeg","png","gif","webp","svg","bmp","avif","heic","heif"].includes(extension))return"image";
  if(type.startsWith("audio/")||["mp3","m4a","aac","wav","ogg","flac","opus"].includes(extension))return"audio";
  if(type.startsWith("video/")||["mp4","mov","m4v","webm","avi","mkv"].includes(extension))return"video";
  if(type==="application/pdf"||extension==="pdf")return"pdf";
  return"file";
}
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
  try{
    const response=await fetch("https://registry.npmjs.org/@inoku%2Flifedrive/latest",{cache:"no-store"});
    if(!response.ok)return;
    const release=await response.json() as {version?:unknown};
    if(typeof release.version==="string"&&release.version)updateManifest.value={product:"LifeDriveServerApp",version:release.version,releasedAt:"",command:"npx --yes @inoku/lepan@latest --upgrade"};
  }catch{/* The update notice stays hidden if npm cannot be checked. */}
}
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
async function changeFilePage(page:number){
  requestedFilePage.value=Math.max(1,Math.min(page,filePageCount.value));
  await nextTick();
  filesHeading.value?.scrollIntoView({block:"start"});
  filesHeading.value?.focus({preventScroll:true});
}
function changeFilePageSize(size:number){filePageSize.value=size;void changeFilePage(1)}
function handleItemClick(item:Item){selectionMode.value?toggleSelection(item):clickItem(item)}
function handleItemDoubleClick(item:Item){if(!selectionMode.value)doubleClickItem(item)}
function handleItemActivate(item:Item){selectionMode.value?toggleSelection(item):activate(item)}
function clickItem(item:Item){
  if(itemClickTimer)clearTimeout(itemClickTimer);
  itemClickTimer=window.setTimeout(()=>{item.kind==="folder"?openFolder(item):openPreview(item);itemClickTimer=undefined},220);
}
function doubleClickItem(item:Item){
  if(itemClickTimer){clearTimeout(itemClickTimer);itemClickTimer=undefined}
  showDetails(item);
}
function activate(item:Item){item.kind==="folder"?openFolder(item):openPreview(item)}
function releasePreviewUrl(){if(previewUrl.value){releaseObjectUrl(previewUrl.value);previewUrl.value=""}previewText.value=null;previewError.value=""}
function releaseBackupPreviewUrl(){releaseObjectUrl(backupPreviewUrl.value);backupPreviewUrl.value=""}
function stopPreviewWork(){previewRun.value++;previewPreload?.abort();previewPreload=undefined;previewPreloadStarted=false}
function remotePreviewSource(object:RemoteObject,area:StorageArea):PreviewSource{
  return {
    key:JSON.stringify([householdScope(),householdGeneration(),area,object.path,object.content_id||object.modified_at,object.plaintext_size]),
    load:async signal=>{
      const url=await fileContentUrl(object,area);
      if(signal.aborted)return null;
      const response=await fetch(url,{credentials:"omit",signal});
      if(!response.ok)throw new Error("preview.preload_failed");
      const blob=await response.blob();
      if(blob.size!==Number(object.plaintext_size))throw new Error("preview.incomplete_read");
      return object.media_type?blob.slice(0,blob.size,object.media_type):blob;
    },
  };
}
function itemPreviewSource(item:Item):PreviewSource{
  const remote=item.remoteId?remoteObjects.value[item.remoteId]:undefined;
  if(remote)return remotePreviewSource(remote,"files");
  return {key:JSON.stringify([householdScope(),householdGeneration(),"local",item.id,item.blobId]),load:async()=>item.blobId?getFileBlob(item.blobId):null};
}
function previewWindow():PreviewSource[]{
  if(modal.value==="preview"&&modalItem.value){
    const current=modalItem.value,index=previewItems.value.findIndex(item=>item.id===current.id);
    const next=index<0?[]:previewItems.value.slice(index+1).filter(item=>item.kind==="image"||item.kind==="video").slice(0,2);
    return [current,...next].map(itemPreviewSource);
  }
  if(modal.value==="backupPreview"&&backupPreview.value){
    const current=backupPreview.value,index=syncedObjects.value.findIndex(item=>item.path===current.path);
    const next=index<0?[]:syncedObjects.value.slice(index+1).filter(item=>["image","video"].includes(remoteKind(item.kind))).slice(0,2);
    return [current,...next].map(item=>remotePreviewSource(item,"backups"));
  }
  return [];
}
function trimPreviewCache(){const keep=new Set(previewWindow().map(source=>source.key));for(const key of previewCache.keys())if(!keep.has(key))previewCache.delete(key)}
async function preloadNextMedia(run:number){
  if(run!==previewRun.value||previewPreloadStarted)return;
  previewPreloadStarted=true;
  trimPreviewCache();
  const scope=householdScope(),generation=householdGeneration(),controller=new AbortController();
  previewPreload=controller;
  for(const source of previewWindow().slice(1)){
    if(controller.signal.aborted||run!==previewRun.value)return;
    if(previewCache.has(source.key))continue;
    // Give an unavailable neighbor a deadline without stopping the second one.
    const request=new AbortController(),cancel=()=>request.abort();
    controller.signal.addEventListener("abort",cancel,{once:true});
    const timeout=window.setTimeout(cancel,45000);
    try{
      const blob=await source.load(request.signal);
      if(request.signal.aborted||run!==previewRun.value||scope!==householdScope()||generation!==householdGeneration())continue;
      if(blob)previewCache.set(source.key,blob);
    }catch{/* Speculative failures must never interrupt the displayed media. */}
    finally{clearTimeout(timeout);controller.signal.removeEventListener("abort",cancel)}
  }
}
function previewMediaLoaded(event:Event){
  const media=event.currentTarget as HTMLMediaElement|HTMLImageElement;
  const url=modal.value==="preview"?previewUrl.value:modal.value==="backupPreview"?backupPreviewUrl.value:"";
  if(url&&media.currentSrc===url&&media.dataset.previewRun===String(previewRun.value))void preloadNextMedia(previewRun.value);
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
  // An image is its own cover, streamed from the drive, so images show first.
  for(const item of visible.filter(item=>item.kind==="image")){
    if(run!==thumbnailRun)return;
    try{const url=await fileContentUrl(remoteObjects.value[item.remoteId!]);if(run!==thumbnailRun)return;thumbnailUrls.value[item.id]=url}catch{/* the file icon stays */}
  }
  // A video's cover is drawn by the node, never by downloading the video here.
  // The node answers "pending" while it makes one; ask again after the delay it
  // names, a few rounds, while this page of covers is still the one shown.
  let waiting=visible.filter(item=>item.kind==="video");
  for(let round=0;round<4&&waiting.length;round++){
    const still:Item[]=[];let delay=3;
    for(const item of waiting){
      if(run!==thumbnailRun)return;
      try{
        const poster=await videoPoster(remoteObjects.value[item.remoteId!]);
        if(run!==thumbnailRun)return;
        if(poster.status==="ready"&&poster.bytes)thumbnailUrls.value[item.id]=`data:${poster.media_type||"image/jpeg"};base64,${poster.bytes}`;
        else if(poster.status==="pending"){still.push(item);delay=Math.max(delay,Number(poster.retry_after)||3)}
      }catch{/* the video icon stays */}
    }
    waiting=still;
    if(waiting.length)await new Promise(resolve=>window.setTimeout(resolve,Math.min(30,delay)*1000));
  }
}
function releaseObjectUrl(url:string){if(url.startsWith("blob:"))URL.revokeObjectURL(url)}
// Resolves once the browser holds the whole picture, so swapping it in for the
// cover never shows a half-drawn image.
async function loadImage(url:string){
  try {
    await new Promise<void>((resolve,reject)=>{const image=new Image();image.onload=()=>resolve();image.onerror=()=>reject(new Error("image"));image.src=url});
  }catch(error){if(/^https?:/.test(url))await checkNode();throw error}
}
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
async function openPreview(item:Item){
  if(item.kind==="folder")return openFolder(item);
  selected.value=null;menuId.value=null;modalItemId.value=item.id;releasePreviewUrl();previewLoading.value=true;videoLoading.value=item.kind==="video";modal.value="preview";
  stopPreviewWork();trimPreviewCache();
  const run=previewRun.value,current=()=>run===previewRun.value&&modal.value==="preview"&&modalItemId.value===item.id;
  try{
    const cached=previewCache.get(itemPreviewSource(item).key);
    if(cached){previewUrl.value=URL.createObjectURL(cached);return}
    // Stream remote media so large videos can start and seek immediately.
    // If preparing that URL fails, a recent upload may still be stored locally.
    const remote=item.remoteId?remoteObjects.value[item.remoteId]:undefined;
    if(remote&&!isTextFile(item)){
      if(nodeConnection.value==="offline")void checkNode();
      try{
        const url=await fileContentUrl(remote,"files",item.kind==="video");
        if(!current())return;
        if(item.kind==="image")await loadImage(url);
        if(current()){previewUrl.value=url;if(item.kind==="image")void preloadNextMedia(run)}
      }catch(error){
        if(!current())return;
        const blob=item.blobId?await getFileBlob(item.blobId):null;
        if(!current())return;
        if(!blob)throw error;
        previewUrl.value=URL.createObjectURL(blob);
      }
    }else{
      const blob=await ensureItemBlob(item);
      if(!current())return;
      if(blob){
        if(isTextFile(item)){const text=await blob.text();if(current())previewText.value=text}
        else previewUrl.value=URL.createObjectURL(blob);
      }else if(!item.demo)throw new Error("preview.file_unavailable");
    }
  }catch{
    if(current())previewError.value=t("This file could not be opened from LifeDrive.");
  }finally{
    if(current()){
      previewLoading.value=false;
      if(!previewUrl.value||previewError.value)videoLoading.value=false;
    }
  }
}
function navigatePreview(direction:number){const current=modalItem.value;if(!current)return;const index=previewItems.value.findIndex(item=>item.id===current.id);if(index<0)return;const next=previewItems.value[(index+direction+previewItems.value.length)%previewItems.value.length];if(next)openPreview(next)}
function previewDetails(){const item=modalItem.value;if(!item)return;modal.value=null;showDetails(item)}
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
  const entries=Array.from(dataTransfer.items).filter(item=>item.kind==="file").map(item=>typeof item.webkitGetAsEntry==="function"?item.webkitGetAsEntry():null).filter((entry):entry is FileSystemEntry=>Boolean(entry));
  if(entries.length){for(const entry of entries)await walkDroppedEntry(entry,"",files,directories);return{files,directories:[...directories]}}
  for(const file of Array.from(dataTransfer.files)){const relativePath=file.webkitRelativePath||file.name;files.push({file,relativePath});const parts=relativePath.split("/").filter(Boolean);parts.pop();let current="";for(const part of parts){current=current?`${current}/${part}`:part;directories.add(current)}}
  return{files,directories:[...directories]};
}
function joinRemotePath(parent:string,relative:string){const clean=relative.split("/").filter(Boolean).join("/");return clean?`${parent==="/"?"":parent}/${clean}`:parent}
function relativeParent(path:string){const index=path.lastIndexOf("/");return index<0?"":path.slice(0,index)}
function updateTransfer(id:string,changes:Partial<Transfer>){const transfer=transfers.value.find(item=>item.id===id);if(transfer)Object.assign(transfer,changes)}
function remoteKind(value:string):Kind{return ["folder","image","audio","video","pdf","file"].includes(value)?value as Kind:"file"}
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
  const kind=remoteKind(remote.kind),parent=remote.parent_id==="root"?null:known?known.get(remote.parent_id):items.value.find(item=>item.id===remote.parent_id||item.remoteId===remote.parent_id);
  const modifiedAt=remoteDate(remote.modified_at);
  return {id:remote.object_id,name:remote.display_name,kind,parentId:parent?.id??(remote.parent_id==="root"||remote.parent_id==="/"?null:remote.parent_id),sizeBytes:Number(remote.plaintext_size)||0,size:kind==="folder"?t("Folder"):formatSize(Number(remote.plaintext_size)||0),modified:trashed?t("Deleted from LifeDrive"):modifiedAt?new Date(modifiedAt).toLocaleDateString(language.value,{month:"short",day:"numeric"}):"—",modifiedAt,detail:t("Stored on LifeDrive · Direct Leither File path"),accent:accent(kind),protected:true,mimeType:remote.media_type,remoteId:remote.original_path||remote.object_id,trashPath:remote.trash_path,trashedAt:trashed?modifiedAt:null};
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
  try{
    const remoteTrash=await listLeitherTrash();
    if(run!==trashListingRun||authState.value!=="authenticated")return;
    for(const object of remoteTrash){
      const originalPath=object.original_path||object.path;
      const local=items.value.find(item=>item.remoteId===originalPath||item.id===originalPath);
      if(local){local.trashedAt=local.trashedAt||Date.now();local.trashPath=object.trash_path;local.modified=t("Deleted from LifeDrive");local.protected=true}
      else items.value.push(remoteItem(object,true));
    }
  }catch{notify(t("Could not refresh Trash. Showing any saved items."))}
}
async function loadNodeHealth(){
  try{const health=await getLeitherHealth();installedServerVersion.value=health.server_version??"";nodeId.value=health.node_id??""}catch{/* Folder listing reports connection failures. */}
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
  const scope=householdScope(),generation=householdGeneration();if(!scope||(scope===cacheScope&&generation===cacheGeneration))return;
  stopPreviewWork();previewCache.clear();
  const known=new Set(recovered.value.map(item=>item.id));
  for(const item of items.value)if(item.blobId&&!known.has(item.id))recovered.value.push({...item,remoteId:undefined,parentId:null,trashedAt:null,trashPath:undefined,protected:false,detail:t("Saved in this browser before the drive changed")});
  items.value=[];shares.value=[];remoteObjects.value={};sharedLinks.value=[];pendingDeliveries.value=[];
  folderListingRun++;searchListingRun++;folderChoicesRun++;trashListingRun++;syncedRun++;contentSearchRun++;thumbnailRun++;
  syncedFolders.value=[];backupTrash.value=[];syncedObjects.value=[];syncedPath.value="";syncedThumbs.value={};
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
    void loadStorageSettings();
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
  stopPairing();const run=pairingRun;
  authBusy.value=true;authError.value="";pairStatus.value=t("Connecting to your node…");
  try{
    const request=await beginBrowserPairing(pairLabel.value);
    if(run!==pairingRun)return;
    await nextTick();
    if(!pairCanvas.value)return;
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
  profileAvatarFile.value=null;profileAvatarError.value="";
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
  try{profileAvatarDataUrl.value=await readAvatarFile(file);profileAvatarFile.value=file}catch{profileAvatarError.value=t("That image could not be opened.")}
}

// A shared link carries only an opaque token: the drive MID and the item path
// stay out of the URL. share_open resolves it after checking expiry and the
// distinct-browser count, then returns the locator the page reads over /mm/.
function formatShareExpiry(value:string){const parsed=Date.parse(value);return Number.isFinite(parsed)?new Date(parsed).toLocaleString(language.value):value}
function shareNodeId(){return [nodeId.value,linkedNodeId()].find(isNodeId)??""}
function shareLinkFor(token:string){
  if(!demoMode){
    const node=shareNodeId();
    // The public client resolves the sender's node; never give a recipient
    // the owner's LAN address or node-hosted application path.
    return node?`http://drive.lepan.org/?n=${encodeURIComponent(node)}#share=${encodeURIComponent(token)}`:"";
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
  }catch{profile.value=previousProfile;profileSaveError.value=t("Your profile could not be saved on the LifeDrive node.");notify(t("Your profile could not be saved. Open your profile and try again."),6500)}
  finally{profileSaving.value=false;profileSavePending.value=false}
}
async function signOutOwner(){stopPairing();stopInvitePoll();if(!demoMode)await forgetHouseholdDevice();forgetHousehold();pairLabel.value=defaultBrowserName();pairedBinding.value=null;devices.value=[];pendingDevices.value=[];members.value=[];sharedLinks.value=[];pendingDeliveries.value=[];ownerMid.value="";ownerSession.value=null;profile.value=null;storageSettings.value=null;storageLimitGb.value="";storageRestartRequired.value=false;authState.value="required";modal.value=null;selected.value=null;clearSelection();authError.value=""}
const uploadControllers=shallowReactive(new Map<string,AbortController>());
const checkingCancellations=new Set<string>();
const pendingLinkCancellations=computed(()=>transfers.value.filter(transfer=>transfer.status==="cancelling"&&transfer.cancellation?.kind==="link"&&transfer.cancellation.token===activeShareToken.value&&!uploadControllers.has(transfer.id)));
async function settleCancellation(transfer:Transfer,result:UploadCancellationResult){
  if(result==="pending"){
    updateTransfer(transfer.id,{status:"cancelling",detail:t("Cancellation pending. Return to this page to retry."),saving:false});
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
function cancelUpload(id:string){
  const transfer=transfers.value.find(row=>row.id===id);if(!transfer)return;
  if(transfer.saving){notify(t("This file has already finished uploading. It may still be saving on the server, so it could not be cancelled."));return}
  updateTransfer(id,{status:"cancelling",detail:t("Cancellation pending. Return to this page to retry.")});
  const controller=uploadControllers.get(id);
  if(controller)controller.abort();else void retryCancellation(transfer);
}
async function runUploads(candidates:UploadCandidate[]){
  if(uploadRunning.value||!candidates.length)return false;
  const uploadGeneration=householdGeneration();
  uploadRunning.value=true;
  const jobs=candidates.map(candidate=>{const kind=fileKind(candidate.file.name,candidate.file.type);return{...candidate,kind,transfer:{id:`t_${randomId()}`,name:candidate.file.name,detail:t("{0} · Waiting to upload", formatSize(candidate.file.size)),progress:1,status:"active",kind} as Transfer}});
  for(const job of jobs)uploadControllers.set(job.transfer.id,new AbortController());
  transfers.value.unshift(...jobs.map(job=>job.transfer));
  notify(t("{0} file{1} uploading in the background. Keep this page open until finished, especially for large files.", jobs.length, jobs.length===1?" is":"s are"),6500);
  let completed=0,failed=0,cancelled=0;
  try{
    for(const {file,parentPath,parentId,kind,transfer} of jobs){
      const controller=uploadControllers.get(transfer.id)!;
      if(controller.signal.aborted){uploadControllers.delete(transfer.id);await settleCancellation(transfer,"cancelled");cancelled++;continue}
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
      }finally{uploadControllers.delete(transfer.id)}
    }
  }finally{void refreshThumbnails();uploadRunning.value=false}
  if(cancelled)void syncFromLeither();
  if(!failed&&completed)notify(t("{0} file{1} uploaded to LifeDrive.", completed, completed===1?"":"s"));
  else if(completed)notify(t("{0} uploaded; {1} need{2} attention in Transfers.", completed, failed, failed===1?"s":""),5200);
  else if(failed)notify(t("{0} upload{1} failed. Open Transfers for details.", failed, failed===1?"":"s"),5200);
  return true;
}
async function upload(){
  if(uploadRunning.value||!pendingFiles.value.length)return;
  const parentPath=folderPath(currentFolder.value),parentId=folderId.value;
  const candidates=pendingFiles.value.map(file=>({file,parentPath,parentId}));
  pendingFiles.value=[];modal.value=null;
  await runUploads(candidates);
}
async function onDriveDrop(event:DragEvent){
  driveDragDepth=0;driveDropActive.value=false;
  const dataTransfer=event.dataTransfer;if(!dataTransfer)return;
  if(uploadRunning.value){notify(t("An upload is already running. Drop these items again when it finishes."),5200);return}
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
function warnBeforeUnload(event:BeforeUnloadEvent){if(!uploadRunning.value)return;event.preventDefault();event.returnValue=""}
async function createFolder(){
  const name=folderName.value.trim();if(!name)return;
  const local:Item={id:`fld_${randomId()}`,name,kind:"folder",parentId:folderId.value,sizeBytes:0,size:t("Empty folder"),modified:t("Just now"),modifiedAt:Date.now(),detail:t("Saved locally · Sending to LifeDrive"),accent:"folder-new",protected:false};
  items.value.unshift(local);folderName.value="";modal.value=null;
  try{const {object:remote,changed}=await createFolderOnLeither(name,folderPath(currentFolder.value));remoteObjects.value[remote.object_id]=remote;Object.assign(local,{detail:t("Stored on LifeDrive · Direct Leither File path"),protected:true,remoteId:remote.object_id});notify(changed?t("{0} created on LifeDrive.", name):t("{0} was already in your LifeDrive.", name))}
  catch(error){const code=error instanceof Error?error.message:"lifedrive.remote.unavailable";local.detail=t("Saved locally · LifeDrive folder creation failed");notify(t("{0} was saved locally. LifeDrive refused it: {1}", name, code))}
}
async function download(item:Item){
  if(item.kind==="folder")return openFolder(item);
  const share=activeShareToken.value&&location.hash===`#share=${activeShareToken.value}`?shares.value.find(candidate=>candidate.token===activeShareToken.value&&candidate.itemId===item.id):undefined;
  if(share&&share.expiresAt<=Date.now())return notify(t("This share link has expired."));
  if(share&&share.downloads>=share.maxDownloads)return notify(t("This share link has reached its download limit."));
  let blob=await ensureItemBlob(item);if(!blob&&item.demo)blob=new Blob([t("Inoku demo item\nName: {0}\n{1}\n", item.name, item.detail)],{type:"text/plain"});if(!blob)return notify(t("The file could not be read from LifeDrive."));
  const url=URL.createObjectURL(blob),a=document.createElement("a");a.href=url;a.download=item.name;a.style.display="none";document.body.appendChild(a);a.click();a.remove();setTimeout(()=>URL.revokeObjectURL(url),1000);
  if(share)share.downloads+=1;
  notify(share?`${item.name} downloaded · ${share.maxDownloads-share.downloads} remaining.`:`${item.name} downloaded.`)
}
function openRename(item:Item){modalItemId.value=item.id;editName.value=item.name;menuId.value=null;modal.value="rename"}
async function rename(){
  const item=modalItem.value,name=editName.value.trim();if(!item||!name)return;const wasRemote=Boolean(item.remoteId);
  if(items.value.some(candidate=>candidate.id!==item.id&&candidate.parentId===item.parentId&&!candidate.trashedAt&&candidate.name===name))return notify(t("An item with that name already exists here."));
  try{if(item.remoteId){const parent=item.parentId?items.value.find(candidate=>candidate.id===item.parentId)??null:null,result=await moveOnLeither(item.remoteId,folderPath(parent),name);replaceRemotePrefix(result.source_path,result.destination_path)}item.name=name;item.modified=t("Just now");item.modifiedAt=Date.now();modal.value=null;notify(wasRemote?t("Item renamed on LifeDrive."):t("Item renamed locally."))}
  catch{notify(t("Rename could not be completed on LifeDrive."))}
}
function descendants(id:string){const out=new Set([id]);let changed=true;while(changed){changed=false;for(const i of items.value)if(i.parentId&&out.has(i.parentId)&&!out.has(i.id)){out.add(i.id);changed=true}}return out}
const moveFolders=computed(()=>{const excluded=modalItem.value?descendants(modalItem.value.id):new Set<string>();return items.value.filter(i=>i.kind==="folder"&&!i.trashedAt&&!excluded.has(i.id))});
const batchMoveFolders=computed(()=>{const excluded=new Set<string>();for(const item of selectedItems.value)for(const id of descendants(item.id))excluded.add(id);return items.value.filter(item=>item.kind==="folder"&&!item.trashedAt&&!excluded.has(item.id))});
const batchDestinationUnchanged=computed(()=>(destination.value==="root"?null:destination.value)===folderId.value);
function openMove(item:Item){modalItemId.value=item.id;destination.value=item.parentId??"root";menuId.value=null;modal.value="move"}
async function move(){
  const item=modalItem.value;if(!item)return;const wasRemote=Boolean(item.remoteId),parentId=destination.value==="root"?null:destination.value,parent=parentId?items.value.find(candidate=>candidate.id===parentId)??null:null;
  if(items.value.some(candidate=>candidate.id!==item.id&&candidate.parentId===parentId&&!candidate.trashedAt&&candidate.name===item.name))return notify(t("An item with that name already exists there."));
  try{if(item.remoteId){const result=await moveOnLeither(item.remoteId,folderPath(parent),item.name);replaceRemotePrefix(result.source_path,result.destination_path)}item.parentId=parentId;item.modified=t("Just now");item.modifiedAt=Date.now();modal.value=null;selected.value=null;notify(wasRemote?t("Item moved on LifeDrive."):t("Item moved locally."))}
  catch{notify(t("Move could not be completed on LifeDrive."))}
}
function copiedName(item:Item){if(item.kind==="folder")return`${item.name} copy`;const index=item.name.lastIndexOf(".");return index>0?`${item.name.slice(0,index)} copy${item.name.slice(index)}`:`${item.name} copy`}
function cloneTree(sourceId:string,parentId:string|null,rootName:string,sourcePrefix?:string,destinationPrefix?:string,isRoot=true):Item[]{
  const source=items.value.find(i=>i.id===sourceId);if(!source)return[];const children=items.value.filter(i=>i.parentId===sourceId&&!i.trashedAt),id=`copy_${randomId()}`,remoteId=source.remoteId&&sourcePrefix&&destinationPrefix&&source.remoteId.startsWith(sourcePrefix)?destinationPrefix+source.remoteId.slice(sourcePrefix.length):undefined;
  const copy:Item={...source,id,name:isRoot?rootName:source.name,parentId,modified:t("Just now"),modifiedAt:Date.now(),protected:Boolean(remoteId),trashedAt:null,originalParentId:undefined,trashPath:undefined,remoteId};items.value.push(copy);const made=[copy];for(const child of children)made.push(...cloneTree(child.id,id,rootName,sourcePrefix,destinationPrefix,false));return made;
}
async function copyOne(item:Item){
  const name=copiedName(item),parent=item.parentId?items.value.find(candidate=>candidate.id===item.parentId)??null:null;if(items.value.some(candidate=>candidate.parentId===item.parentId&&!candidate.trashedAt&&candidate.name===name))return false;
  if(item.remoteId){const result=await copyOnLeither(item.remoteId,folderPath(parent),name);cloneTree(item.id,item.parentId,name,result.source_path,result.destination_path)}else cloneTree(item.id,item.parentId,name);return true;
}
async function copyItem(item:Item){menuId.value=null;const wasRemote=Boolean(item.remoteId);try{const copied=await copyOne(item);notify(copied?`${item.name} copied${wasRemote?t(" on LifeDrive"):t(" locally")}.`:t("A copy with that name already exists."))}catch{notify(t("Copy could not be completed on LifeDrive."))}}
async function copySelected(){const chosen=[...selectedItems.value];let completed=0;for(const item of chosen){try{if(await copyOne(item))completed++}catch{}}clearSelection();notify(t("{0} of {1} item{2} copied.", completed, chosen.length, chosen.length===1?"":"s"))}
function openBatchMove(){if(!selectedItems.value.length)return;destination.value=folderId.value??"root";modal.value="batchMove"}
async function moveSelected(){
  const chosen=[...selectedItems.value];if(!chosen.length)return;const parentId=destination.value==="root"?null:destination.value,parent=parentId?items.value.find(candidate=>candidate.id===parentId)??null:null,now=Date.now();let completed=0;
  for(const item of chosen){try{if(item.remoteId){const result=await moveOnLeither(item.remoteId,folderPath(parent),item.name);replaceRemotePrefix(result.source_path,result.destination_path)}item.parentId=parentId;item.modified=t("Just now");item.modifiedAt=now;completed++}catch{}}
  modal.value=null;clearSelection();notify(t("{0} of {1} item{2} moved.", completed, chosen.length, chosen.length===1?"":"s"))
}
function markTrashed(item:Item,trashPath?:string){const ids=descendants(item.id),ts=Date.now();for(const candidate of items.value)if(ids.has(candidate.id)){candidate.trashedAt=ts;candidate.originalParentId=candidate.parentId;candidate.modified=t("Deleted just now");candidate.modifiedAt=ts}item.trashPath=trashPath}
async function trashOne(item:Item){let trashPath:string|undefined;if(item.remoteId){const result=await trashOnLeither(item.remoteId);trashPath=result.trash_path}markTrashed(item,trashPath)}
async function trashItem(item:Item){const wasRemote=Boolean(item.remoteId);try{await trashOne(item);selected.value=null;menuId.value=null;notify(t("{0} moved to Trash{1}.", item.name, wasRemote?t(" on LifeDrive"):t(" locally")))}catch{notify(t("The item could not be moved to Trash on LifeDrive."))}}
async function trashSelected(){const chosen=[...selectedItems.value];if(!chosen.length)return;let completed=0;for(const item of chosen){try{await trashOne(item);completed++}catch{}}clearSelection();notify(t("{0} of {1} item{2} moved to Trash.", completed, chosen.length, chosen.length===1?"":"s"))}
async function restore(item:Item){
  const wasRemote=Boolean(item.remoteId&&item.trashPath),originalParentPath=item.remoteId?.slice(0,item.remoteId.lastIndexOf("/"))||"/",parent=items.value.find(i=>!i.trashedAt&&i.kind==="folder"&&(i.id===item.originalParentId||i.remoteId===originalParentPath))??null;
  try{if(item.remoteId&&item.trashPath){const result=await restoreOnLeither(item.trashPath,parent?folderPath(parent):originalParentPath,item.name);replaceRemotePrefix(item.remoteId,result.destination_path)}for(const candidate of items.value)if(descendants(item.id).has(candidate.id))candidate.trashedAt=null;item.parentId=parent?.id??(originalParentPath==="/"?null:originalParentPath);item.trashPath=undefined;item.modified=t("Restored just now");item.modifiedAt=Date.now();notify(`${item.name} restored${wasRemote?t(" on LifeDrive"):t(" locally")}.`)}
  catch{notify(t("The item could not be restored on LifeDrive."))}
}
async function purge(ids:Set<string>){const gone=items.value.filter(i=>ids.has(i.id)),remaining=items.value.filter(i=>!ids.has(i.id));items.value=remaining;const used=new Set(remaining.map(i=>i.blobId).filter(Boolean));for(const id of new Set(gone.map(i=>i.blobId).filter(Boolean) as string[]))if(!used.has(id))await deleteFileBlob(id)}
async function deleteForever(item:Item){if(!confirm(t("Permanently delete “{0}”? This cannot be undone.", item.name)))return;try{if(item.trashPath)await purgeOnLeither(item.trashPath);await purge(descendants(item.id));notify(t("{0} permanently removed from LifeDrive.", item.name))}catch{notify(t("Permanent deletion failed; the item remains in Trash."))}}
async function emptyTrash(){if(!trashItems.value.length||!confirm(t("Permanently remove every item in Trash?")))return;const roots=[...trashItems.value],total=roots.length;let completed=0;for(const item of roots){try{if(item.trashPath)await purgeOnLeither(item.trashPath);await purge(descendants(item.id));completed++}catch{}}notify(completed===total?t("Trash emptied."):t("{0} of {1} Trash items permanently removed.", completed, total))}
function localDateTime(time:number){const date=new Date(time),offset=date.getTimezoneOffset()*60000;return new Date(time-offset).toISOString().slice(0,16)}
function randomIndex(length:number){const limit=Math.floor(256/length)*length,bytes=new Uint8Array(1);do{crypto.getRandomValues(bytes)}while(bytes[0]>=limit);return bytes[0]%length}
function generateSharePassword(){
  const upper="ABCDEFGHJKLMNPQRSTUVWXYZ",lower="abcdefghijkmnopqrstuvwxyz",digits="23456789",all=upper+lower+digits,characters=[upper[randomIndex(upper.length)],lower[randomIndex(lower.length)],digits[randomIndex(digits.length)]];
  while(characters.length<6)characters.push(all[randomIndex(all.length)]);
  for(let index=characters.length-1;index>0;index--){const swap=randomIndex(index+1);[characters[index],characters[swap]]=[characters[swap],characters[index]]}
  sharePassword.value=characters.join("");
}
function openShare(item:Item){
  modalItemId.value=item.id;shareExpiresAt.value=localDateTime(Date.now()+7*24*60*60*1000);shareMaxDownloads.value=10;sharePasswordEnabled.value=false;sharePassword.value="";shareCreatedToken.value="";shareLink.value="";menuId.value=null;modal.value="share";
}
function toggleSharePassword(){sharePasswordEnabled.value=!sharePasswordEnabled.value;if(sharePasswordEnabled.value&&!sharePassword.value)generateSharePassword()}
function openRequestFiles(item:Item|null){
  modalItemId.value=item?.id??null;shareExpiresAt.value=localDateTime(Date.now()+7*24*60*60*1000);
  requestMaxMb.value=100;requestMaxUploads.value=5;requestPassword.value="";generateRequestPassword();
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
      requestMaxUploads.value,requestPassword.value,Math.round(Number(requestMaxMb.value)*1024*1024));
    shareCreatedToken.value=created.share.token;shareLink.value=shareLinkFor(created.share.token);
    if(activeView.value==="sharing")void loadShares();
  }catch(error){
    const code=error instanceof Error?error.message:"";
    notify(code.includes("invalid_path")?t("That folder is not on your LifeDrive yet, so it cannot receive files."):
      code.includes("invalid_size_limit")?t("Choose a size limit between 1 MB and 2048 MB."):
      code.includes("password")?t("An upload link needs a password of 4-64 characters."):
      t("LifeDrive could not create that upload link."));
  }
  finally{requestBusy.value=false}
}
async function createShareLink(){
  const item=modalItem.value,expiresAt=Date.parse(shareExpiresAt.value);if(shareCreating.value||!item||!shareSettingsValid.value||!Number.isFinite(expiresAt))return;
  if(!demoMode&&!shareNodeId())return notify(t("The node address is not ready. Reconnect to LifeDrive before creating or copying a share link."));
  shareCreating.value=true;
  try{
    const password=sharePasswordEnabled.value?sharePassword.value:"";
    const created=await createShareOnLeither(itemPath(item),item.kind==="folder"?"folder":"file",new Date(expiresAt).toISOString(),shareMaxDownloads.value,password);
    const token=created.share.token;
    const record:ShareRecord={token,itemId:item.id,createdAt:Date.now(),expiresAt,maxDownloads:shareMaxDownloads.value,downloads:0,password:password||undefined};
    shares.value.push(record);shareCreatedToken.value=token;shareLink.value=shareLinkFor(token);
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
async function copySharePassword(){const password=createdShare.value?.password??"";try{await navigator.clipboard.writeText(password);notify(t("Share password copied."))}catch{notify(t("Copy the password manually."))}}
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
function resetFilters(){kindFilter.value="all";protectionFilter.value="all";sortBy.value="Recently modified";sortAscending.value=false}
function itemLocation(item:Item){return items.value.find(parent=>parent.id===item.parentId)?.name??t("Home")}
function isShareRequest(){return /^#share=([\w-]+)$/.test(location.hash)}
async function openSharedItem(){
  const shareMatch=location.hash.match(/^#share=([\w-]+)$/);
  shareVisit.value=!!shareMatch;
  if(shareMatch){
    // Resolve through the node: a visitor has no device identity and no local
    // record of the share. share_open enforces expiry and the distinct-browser
    // limit, then returns the locator to read over /mm/.
    modalItemId.value=null;shareAccessBlocked.value=false;
    sharedVisitor.value=null;shareAccessError.value="";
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
    const resolved=await resolveShareToken(activeShareToken.value,password);
    sharedVisitor.value={
      name:resolved.name,kind:resolved.share.kind,
      url:shareContentUrl(resolved.share_mid,resolved.name),
      expiresAt:resolved.share.expires_at,maxBytes:Number(resolved.share.max_bytes)||0,
      viewersUsed:resolved.share.viewers_used,maxViewers:resolved.share.max_viewers,
    };
    sharePasswordPrompt.value=false;shareAccessError.value="";linkUploadPassword.value=password;
    retryPendingCancellations();
    // Any other shared file opens directly too: the browser shows or saves it
    // as it would the file itself. replace(), so Back leaves the link instead
    // of reopening it. Media stays on this page -- see sharedDirect.
    if(resolved.share.kind==="file"&&!sharedDirect.value)location.replace(sharedVisitor.value.url);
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
      t("LifeDrive could not open this share link.");
  }finally{sharePasswordBusy.value=false;traceStep("share_open",began);finishOpenTrace()}
}
// Choosing and sending are two steps, as in the owner's upload modal: the files
// are listed first so the sender can see what they picked before it leaves.
function chooseLinkUploads(event:Event){
  const input=event.target as HTMLInputElement;
  if(linkUploadBusy.value)return;
  for(const file of [...(input.files??[])]){
    linkUploads.value.push({file:markRaw(file),name:file.name,size:file.size,status:"ready",progress:0,detail:t("Ready to send")});
  }
  input.value="";
}
function removeLinkUpload(index:number){
  const row=linkUploads.value[index];if(!row)return;
  if(row.saving)return;
  if(row.transferId&&row.controller){cancelUpload(row.transferId);return}
  linkUploads.value.splice(index,1);
}
async function sendLinkUploads(){
  if(linkUploadBusy.value)return;
  // Pressing the button again is a retry, so failed rows become sendable first.
  for(const row of linkUploads.value)if(row.status==="failed"){row.status="ready";row.progress=0;row.detail=t("Ready to send")}
  if(!linkUploads.value.some(row=>row.status==="ready"))return;
  linkUploadBusy.value=true;
  const sent:string[]=[];
  // Each pass takes the next ready row. A row either leaves the list on success
  // or becomes "failed", so this always terminates.
  for(;;){
    const row=linkUploads.value.find(entry=>entry.status==="ready");
    if(!row)break;
    row.status="sending";row.detail=t("Sending");row.progress=0;
    const controller=markRaw(new AbortController());row.controller=controller;
    const transfer:Transfer={id:`t_${randomId()}`,name:row.name,kind:fileKind(row.name,row.file.type),status:"active",progress:0,detail:t("Sending")};
    row.transferId=transfer.id;transfers.value.unshift(transfer);uploadControllers.set(transfer.id,controller);
    try{
      const stored=await uploadOverLink(row.file,activeShareToken.value,linkUploadPassword.value,progress=>{row.progress=progress;updateTransfer(transfer.id,{progress})},controller.signal,{
        checkpoint:ticket=>updateTransfer(transfer.id,{cancellation:{...ticket}}),
        saving:()=>{controller.signal.throwIfAborted();row.saving=true;row.detail=t("Upload is complete. The server is saving the file.");updateTransfer(transfer.id,{saving:true,detail:row.detail})},
      });
      updateTransfer(transfer.id,{status:"complete",progress:100,saving:false,cancellation:undefined,detail:t("Sent as {0}. It is waiting for the owner to accept it.",stored.display_name)});
      sent.push(stored.display_name);
      // A delivered file leaves the list: the toast reports it, and what remains
      // on screen is only what still needs the sender's attention.
      const index=linkUploads.value.indexOf(row);if(index>=0)linkUploads.value.splice(index,1);
      if(sharedVisitor.value)sharedVisitor.value.viewersUsed=stored.uploads_used;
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
        code.includes("expired")?t("This link has expired"):
        code.includes("password")?t("This link no longer accepts this password"):
        t("LifeDrive could not accept this file");
      updateTransfer(transfer.id,{status:"failed",saving:false,detail:row.detail});
    }finally{uploadControllers.delete(transfer.id);row.controller=undefined;row.saving=false}
  }
  linkUploadBusy.value=false;
  if(sent.length){
    // The file is held for the owner now, not filed. Saying "sent" and nothing
    // else would leave the sender expecting it to be there already.
    notify(sent.length===1?t("Sent as {0}. It is waiting for the owner to accept it.", sent[0]):t("{0} files sent. They are waiting for the owner to accept them.", sent.length),6000);
  }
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
function stopInvitePoll(){window.clearTimeout(invitePollTimer);invitePollTimer=undefined}
// After a device invitation, watch for its approval request, which otherwise
// appears only after a refresh nobody knows to do. Bounded by the node's
// ten-minute invitation window, and stopped once a request shows.
function pollForPendingDevice(until:number){
  stopInvitePoll();
  invitePollTimer=window.setTimeout(async()=>{
    if(pendingDevices.value.length||Date.now()>until||activeView.value!=="settings")return;
    if(nodeConnection.value!=="offline"&&document.visibilityState==="visible")await loadDevices();pollForPendingDevice(until);
  },4000);
}
// The invitation is the same file the phone shares: open it on the new device
// (or send it to the person invited) within ten minutes.
async function inviteDevice(op:"devices.invite"|"household.invite"){
  if(deviceBusy.value)return;
  deviceBusy.value=true;devicesError.value="";
  try{
    const result=await householdCall<Record<string,unknown>>(op);
    const source=(result.file&&typeof result.file==="object"?result.file:result) as Record<string,unknown>;
    const invitation=Object.fromEntries(Object.entries(source).filter(([,value])=>typeof value==="string"||typeof value==="number").sort(([a],[b])=>a.localeCompare(b)));
    const url=URL.createObjectURL(new Blob([JSON.stringify(invitation,null,2)],{type:"application/json"}));
    const link=document.createElement("a");link.href=url;link.download="lifedrive-user.identity.json";link.style.display="none";document.body.appendChild(link);link.click();link.remove();setTimeout(()=>URL.revokeObjectURL(url),1000);
    notify(op==="devices.invite"?t("Invitation saved. Open it on the new device within ten minutes, then approve it here."):t("Invitation saved. Send it to the person you are inviting; it works for ten minutes."),6500);
    if(op==="devices.invite")pollForPendingDevice(Date.now()+10*60*1000);
  }catch(error){devicesError.value=error instanceof Error?error.message:t("The invitation could not be created.")}
  finally{deviceBusy.value=false}
}
// ---- Synced -----------------------------------------------------------------
// Grouped the way the phone groups them (SyncArchives.swift): every top-level
// folder is a device's backup root, and each folder below one is an app's
// archive; an earlier layout kept Photos and Files under the root's iOS folder.
const syncedApps=computed(()=>{
  const folders=syncedFolders.value.filter(object=>object.kind==="folder");
  const parent=(path:string)=>remoteParentPath(path),base=(path:string)=>path.slice(path.lastIndexOf("/")+1);
  const deviceRoots=new Set(folders.filter(folder=>parent(folder.path)==="/").map(folder=>folder.path));
  const builtIn=SYNC_DIRECTORIES.map(([directory])=>directory);
  const grouped=new Map<string,SyncedArchive[]>(builtIn.map(directory=>[directory,[]]));
  for(const folder of folders){
    const directory=base(folder.path),up=parent(folder.path);
    // What is inside it, from the node: bytes held and when the newest file was committed.
    const held={size:Number(folder.tree_size)||0,modifiedAt:folder.tree_modified_at||""};
    if(deviceRoots.has(up)&&directory!=="iOS")grouped.set(directory,[...(grouped.get(directory)??[]),{path:folder.path,deviceRoot:up,legacy:false,...held}]);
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
    if(listing.truncated)notify(t("Some backup folders could not be listed."),6500);
  }catch{if(run===syncedRun)syncedError.value=t("Your backups could not be loaded from LifeDrive.")}
  finally{if(run===syncedRun)syncedLoading.value=false}
}
function openSyncedArchive(path:string,title:string){syncedRoot.value=path;void openSynced(path,title)}
async function openSynced(path:string,title=syncedTitle.value){
  const run=++syncedRun;syncedPath.value=path;syncedTitle.value=title;syncedObjects.value=[];syncedListing.value=true;syncedError.value="";
  try{
    const listing=await listLeitherObjects(path,{area:"backups"});
    if(run!==syncedRun||syncedPath.value!==path)return;
    syncedObjects.value=listing.objects.filter(object=>remoteParentPath(object.path)===path)
      .sort((a,b)=>Number(b.kind==="folder")-Number(a.kind==="folder")||a.display_name.localeCompare(b.display_name));
    void loadSyncedThumbnails(run);
    if(listing.truncated)notify(t("This backup folder listing is incomplete because the node’s listing limit was reached."),6500);
  }catch{if(run===syncedRun)syncedError.value=t("This backup folder could not be loaded.")}
  finally{if(run===syncedRun)syncedListing.value=false}
}
// The same covers as Files: an image is its own cover, and a video's is drawn by
// the node, asked again a few rounds while it answers "pending".
async function loadSyncedThumbnails(run:number){
  const media=syncedObjects.value.filter(object=>!syncedThumbs.value[object.path]&&["image","video"].includes(remoteKind(object.kind)));
  for(const object of media.filter(object=>remoteKind(object.kind)==="image")){
    if(run!==syncedRun)return;
    try{const url=await fileContentUrl(object,"backups");if(run!==syncedRun)return;syncedThumbs.value[object.path]=url}catch{/* the file icon stays */}
  }
  let waiting=media.filter(object=>remoteKind(object.kind)==="video");
  for(let round=0;round<4&&waiting.length;round++){
    const still:RemoteObject[]=[];let delay=3;
    for(const object of waiting){
      if(run!==syncedRun)return;
      try{
        const poster=await videoPoster(object,"backups");
        if(run!==syncedRun)return;
        if(poster.status==="ready"&&poster.bytes)syncedThumbs.value[object.path]=`data:${poster.media_type||"image/jpeg"};base64,${poster.bytes}`;
        else if(poster.status==="pending"){still.push(object);delay=Math.max(delay,Number(poster.retry_after)||3)}
      }catch{/* the video icon stays */}
    }
    waiting=still;
    if(waiting.length)await new Promise(resolve=>window.setTimeout(resolve,Math.min(30,delay)*1000));
  }
}
// A backup's cover, to show the moment its preview opens.
function backupPoster(object:RemoteObject|null){return object&&["image","video"].includes(remoteKind(object.kind))?syncedThumbs.value[object.path]??"":""}
async function openBackupObject(object:RemoteObject){
  if(object.kind==="folder")return openSynced(object.path);
  backupPreview.value=object;releaseBackupPreviewUrl();videoLoading.value=remoteKind(object.kind)==="video";modal.value="backupPreview";
  stopPreviewWork();trimPreviewCache();
  const run=previewRun.value,current=()=>run===previewRun.value&&modal.value==="backupPreview"&&backupPreview.value?.path===object.path;
  const cached=previewCache.get(remotePreviewSource(object,"backups").key);
  if(cached){backupPreviewUrl.value=URL.createObjectURL(cached);return}
  // With a cover the preview stays open on it, and a failed load is a notice.
  try{
    if(nodeConnection.value==="offline")void checkNode();
    const url=await fileContentUrl(object,"backups",remoteKind(object.kind)==="video");
    if(!current())return;
    if(remoteKind(object.kind)==="image")await loadImage(url);
    if(current()){backupPreviewUrl.value=url;if(remoteKind(object.kind)==="image")void preloadNextMedia(run)}
  }catch{if(!current())return;videoLoading.value=false;if(!backupPoster(object))modal.value=null;notify(backupPoster(object)?t("The full picture could not be loaded from LifeDrive."):t("This backup could not be opened."))}
}
async function downloadBackup(object:RemoteObject){
  if(syncedBusy.value)return;
  syncedBusy.value=true;
  try{
    const blob=await readFromLeither(object,"backups"),url=URL.createObjectURL(blob),link=document.createElement("a");
    link.href=url;link.download=object.display_name;link.style.display="none";document.body.appendChild(link);link.click();link.remove();setTimeout(()=>URL.revokeObjectURL(url),1000);
    notify(`${object.display_name} downloaded.`);
  }catch{notify(t("The backup could not be read from LifeDrive."))}
  finally{syncedBusy.value=false}
}
async function copyBackup(object:RemoteObject){
  if(syncedBusy.value)return;
  syncedBusy.value=true;
  try{await copyBackupToFiles(object.path,"/",object.display_name);notify(t("{0} copied to My files.", object.display_name));if(!folderId.value)void syncFromLeither()}
  catch(error){notify(error instanceof Error&&error.message?t("Copy failed: {0}", error.message):t("Copy to My files could not be completed."))}
  finally{syncedBusy.value=false}
}
async function trashBackup(object:RemoteObject){
  if(syncedBusy.value||!confirm(t("Move {0} to Backup trash?", object.display_name)))return;
  syncedBusy.value=true;
  try{await trashOnLeither(object.path,"backups");syncedObjects.value=syncedObjects.value.filter(candidate=>candidate.path!==object.path);backupTrash.value=await listLeitherTrash("backups");notify(t("{0} moved to Backup trash.", object.display_name))}
  catch{notify(t("The backup could not be moved to Backup trash."))}
  finally{syncedBusy.value=false}
}
// Removing one device's backup folder. Revoking a device deliberately leaves
// its copies behind -- they belong to the person, not to the phone that sent
// them -- so this is where they go, on the same trash-then-purge terms as any
// other delete.
// A whole device backup goes to the backup trash like any other backup item.
function deleteBackupFolder(archive:{path:string}){
  const folder=syncedObjects.value.find(object=>object.path===archive.path);
  if(!folder){notify(t("That backup folder is no longer listed. Refresh and try again."));return}
  void trashBackup(folder);
}
async function restoreBackup(object:RemoteObject){
  if(syncedBusy.value)return;
  syncedBusy.value=true;
  try{const original=object.original_path||object.path;await restoreOnLeither(object.trash_path??"",remoteParentPath(original),object.display_name,"backups");backupTrash.value=backupTrash.value.filter(candidate=>candidate!==object);notify(`${object.display_name} restored.`)}
  catch{notify(t("The backup could not be restored."))}
  finally{syncedBusy.value=false}
}
async function purgeBackup(object:RemoteObject){
  if(syncedBusy.value||!confirm(t("Permanently delete {0}? This cannot be undone.", object.display_name)))return;
  syncedBusy.value=true;
  try{await purgeOnLeither(object.trash_path??"","backups");backupTrash.value=backupTrash.value.filter(candidate=>candidate!==object);notify(t("{0} permanently deleted.", object.display_name))}
  catch{notify(t("Permanent deletion failed; the item remains in Backup trash."))}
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
  const name=share.path==="/"?t("Files"):share.path.slice(share.path.lastIndexOf("/")+1);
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
    if(url.protocol!=="https:"||url.hostname!=="lepan.org")return null;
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
  receivedFile.value=null;receivePinned.value=false;receiveError.value="";
  if(!link){receiveNeedsPassword.value=false;receiveError.value=t("Paste a LifeDrive share link, such as http://drive.lepan.org/?n=…#share=…");return}
  if(link.cid){receiveNeedsPassword.value=false;receivedFile.value={name:link.name,cid:link.cid};receiveSaveName.value=link.name;return}
  receiveBusy.value=true;
  try{
    const opened=await openShareOnNode(link.node,link.token,receivePassword.value);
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
function keydown(e:KeyboardEvent){
  if((e.metaKey||e.ctrlKey)&&e.key.toLowerCase()==="k"){e.preventDefault();go("search");nextTick(()=>searchInput.value?.focus())}
  if(modal.value==="preview"&&(e.key==="ArrowLeft"||e.key==="ArrowRight")){e.preventDefault();navigatePreview(e.key==="ArrowLeft"?-1:1)}
  if(e.key==="Escape"){modal.value=null;selected.value=null;menuId.value=null;addMenu.value=false;clearSelection()}
}
function nodeRecovered(){if(authState.value==="authenticated")refreshCurrentListing();retryPendingCancellations()}
function refreshCurrentListing(){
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
  addEventListener("keydown",keydown);addEventListener("hashchange",openSharedItem);addEventListener("beforeunload",warnBeforeUnload);document.addEventListener("visibilitychange",retryPendingCancellations);retryPendingCancellations();
  void openSharedItem();
  if(!shareVisit.value){void loadInstalledVersion();void loadOfficialVersion();void bootstrapOwner()}
});onBeforeUnmount(()=>{stopPreviewWork();previewCache.clear();releaseBackupPreviewUrl();stopNodeConnection();removeEventListener("lifedrive-node-recovered",nodeRecovered);removeEventListener("lifedrive-content-reset",contentResetEvent);thumbnailRun++;contentSearchRun++;stopPairing();stopInvitePoll();removeEventListener("keydown",keydown);removeEventListener("hashchange",openSharedItem);removeEventListener("beforeunload",warnBeforeUnload);document.removeEventListener("visibilitychange",retryPendingCancellations);if(toastTimer)clearTimeout(toastTimer);if(itemClickTimer)clearTimeout(itemClickTimer);releasePreviewUrl();for(const url of Object.values(thumbnailUrls.value))URL.revokeObjectURL(url)});
</script>

<template>
  <!-- A share link renders the shared item and nothing else. It must never fall
       through to the app shell: a visitor has no device identity, and the drive
       is not theirs to browse. There is no dismiss control -- a visitor has
       nowhere to go, and offering one only lands them on the pairing gate. -->
  <div v-if="shareVisit&&sharedDirect" class="share-direct">
    <video v-if="sharedDirect==='video'" :src="sharedVisitor?.url" controls autoplay playsinline></video>
    <img v-else-if="sharedDirect==='image'" :src="sharedVisitor?.url" :alt="sharedVisitor?.name"/>
    <audio v-else :src="sharedVisitor?.url" controls autoplay></audio>
  </div>
  <div v-else-if="shareVisit" class="owner-auth-shell">
    <div class="modal-backdrop">
      <section class="modal-card small-modal">
        <div class="modal-header"><div><p class="eyebrow">{{ t("SHARED ITEM") }}</p><h2>{{shareAccessBlocked?shareAccessError:(sharedVisitor?sharedVisitor.name:t("Opening shared item"))}}</h2></div></div>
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
        <template v-else-if="sharedVisitor&&sharedVisitor.kind==='upload'">
          <p class="share-intro">{{ t("Send files to this LifeDrive. You can add files here; you cannot see what the drive already holds.") }}</p>
          <p class="field-help">{{ t("Up to {0} per file · {1} of {2} files left · expires {3}", formatSize(sharedVisitor.maxBytes), sharedVisitor.maxViewers-sharedVisitor.viewersUsed, sharedVisitor.maxViewers, formatShareExpiry(sharedVisitor.expiresAt)) }}</p>
          <div v-if="linkUploads.length" class="link-upload-list" aria-live="polite">
            <div v-for="(entry,index) in linkUploads" :key="`${entry.name}-${index}`" class="link-upload-file" :class="entry.status">
              <div>
                <strong>{{entry.name}}</strong>
                <small>{{formatSize(entry.size)}} · {{entry.status==='sending'?`${entry.detail} ${entry.progress}%`:entry.detail}}</small>
                <span v-if="entry.status==='sending'" class="storage-track"><span :style="{width:`${entry.progress}%`}"></span></span>
              </div>
              <button v-if="!entry.saving" class="text-button" :aria-label="t(&quot;Cancel {0}&quot;, entry.name)" @click="removeLinkUpload(index)">{{ t("Cancel") }}</button>
            </div>
          </div>
          <div v-for="transfer in pendingLinkCancellations" :key="transfer.id" class="link-upload-file">
            <div><strong>{{transfer.name}}</strong><small>{{transfer.detail}}</small></div>
            <button class="text-button" @click="cancelUpload(transfer.id)">{{ t("Cancel") }}</button>
          </div>
          <input ref="linkUploadInput" class="visually-hidden" type="file" multiple @change="chooseLinkUploads"/>
          <div class="modal-footer">
            <button :class="linkUploadPending?'secondary-button':'primary-button'" :disabled="linkUploadBusy" @click="linkUploadInput?.click()">{{linkUploads.length?t("Add files"):t("Choose files")}}</button>
            <button v-if="linkUploadPending" class="primary-button" :disabled="linkUploadBusy" @click="sendLinkUploads"><Upload :size="17"/>{{linkUploadBusy?t("Sending…"):linkUploadRetry?t("Try again ({0})", linkUploadPending):t("Upload {0} file{1}", linkUploadPending, linkUploadPending===1?'':'s')}}</button>
          </div>
        </template>
        <template v-else-if="sharedVisitor">
          <p class="share-intro">{{ t("Shared from LifeDrive. This link works in any browser and does not require an account.") }}</p>
          <p class="field-help">{{ t("Opened by {0} of {1} browsers · expires {2}", sharedVisitor.viewersUsed, sharedVisitor.maxViewers, formatShareExpiry(sharedVisitor.expiresAt)) }}</p>
          <div class="modal-footer">
            <!-- A folder browses in place: the node's directory index is a page to
                 navigate, and the back button returns here. A file still opens in
                 its own tab so the share card survives the download. -->
            <a class="primary-button" :href="sharedVisitor.url" :target="sharedVisitor.kind==='folder'?'_self':'_blank'" rel="noopener">{{sharedVisitor.kind==='folder'?t("Browse folder"):t("Open file")}}</a>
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
    <section class="owner-auth-card" aria-labelledby="owner-auth-title">
      <label class="language-choice">{{ t("Language") }}<select :value="language" @change="setLanguage(($event.target as HTMLSelectElement).value)"><option v-for="option in languageOptions" :key="option.value" :value="option.value">{{ option.label }}</option></select></label><div class="owner-auth-brand"><span class="brand-mark"><img :src="brandIcon" alt="" width="34" height="34" /></span><strong>{{ t("Inoku") }}</strong></div>
      <template v-if="authState==='checking'">
        <RefreshCw class="preview-spinner owner-auth-spinner" :size="30"/>
        <h1 id="owner-auth-title">{{ t("Opening your LifeDrive…") }}</h1>
        <p>{{ t("LifeDrive is checking this browser’s pairing with your node.") }}</p>
      </template>
      <div v-else class="owner-auth-device">
        <span class="owner-auth-shield"><ShieldCheck :size="29"/></span>
        <p class="eyebrow">{{ t("YOUR LIFEDRIVE") }}</p><h1 id="owner-auth-title">{{pairingStored?t("Reconnect to your drive"):t("Scan with your phone")}}</h1>
        <!-- The phone is the only way in. The browser holds no identity of the
             owner's: the phone approves this browser's own removable pairing. -->
        <template v-if="pairingStored">
          <p>{{ t("This browser is still paired. Reconnect when your node is available.") }}</p>
          <p v-if="authError" class="owner-auth-error" role="alert">{{authError}}</p>
          <button class="primary-button owner-auth-submit" type="button" :disabled="authBusy" @click="reopenPairing"><RefreshCw :size="17" :class="{'preview-spinner':authBusy}"/>{{authBusy?t("Connecting…"):t("Try reconnecting")}}</button>
          <button class="owner-auth-secondary" type="button" :disabled="authBusy" @click="pairingStored=false;authError=''">{{ t("Pair this browser again") }}</button>
        </template>
        <form v-else @submit.prevent="startPairing">
          <p>{{ t("Open LifeDrive on your phone and scan this code. Approve this browser to open your drive; your phone’s identity stays on the phone.") }}</p>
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
      <label class="language-choice">{{ t("Language") }}<select :value="language" :disabled="transfers.some(item => item.status === 'active')" @change="setLanguage(($event.target as HTMLSelectElement).value)"><option v-for="option in languageOptions" :key="option.value" :value="option.value">{{ option.label }}</option></select></label><div class="brand-row"><button class="brand-mark" :aria-label="t(&quot;Inoku home&quot;)" @click="goHome"><img :src="brandIcon" alt="" width="34" height="34" /></button><button class="brand-name" @click="goHome">{{ t("Inoku") }}</button><button class="icon-button sidebar-close" :aria-label="t(&quot;Close menu&quot;)" @click="mobileMenu=false"><X :size="20"/></button></div>
      <nav class="primary-nav" :aria-label="t(&quot;Primary navigation&quot;)"><button v-for="n in nav" :key="n.id" class="nav-item" :class="{active:activeView===n.id}" @click="n.id==='files'?goHome():go(n.id)"><component :is="n.icon" :size="19"/><span>{{n.label}}</span><span v-if="n.badge" class="nav-badge">{{n.badge}}</span></button></nav>
      <div class="sidebar-spacer"></div><section class="storage-card"><div class="storage-title"><span>{{ t("Local storage") }}</span><span>{{ t("{0} in this browser", formatSize(usedBytes)) }}</span></div><div class="storage-track"><span :style="{width:`${driveUsagePercent}%`}"></span></div><button @click="go('settings')">{{ t("View storage") }}<ChevronRight :size="14"/></button></section>
    </aside><div v-if="mobileMenu" class="sidebar-scrim" @click="mobileMenu=false"></div>
    <main class="main-shell">
      <header class="topbar"><button class="icon-button mobile-menu" :aria-label="t(&quot;Open menu&quot;)" @click="mobileMenu=true"><Menu :size="21"/></button><label class="global-search"><Search :size="18"/><input ref="searchInput" v-model="query" type="search" :placeholder="t(&quot;Search your drive&quot;)" :aria-label="t(&quot;Search your drive&quot;)" @focus="activeView='search'"/><kbd>⌘ K</kbd></label><div class="topbar-actions"><button v-if="updateAvailable" class="update-available-button" :aria-label="t(&quot;Update available&quot;)" @click="modal='update'"><ArrowUpFromLine :size="16"/><span>{{ t("Update available") }}</span></button><span v-if="connectionState!=='offline'" class="connection-pill" :class="connectionState"><span></span>{{connectionLabel}}</span><button class="icon-button" :aria-label="t(&quot;Help&quot;)" @click="modal='help'"><CircleHelp :size="19"/></button><button class="avatar avatar-button" :class="{'avatar-has-image':ownerAvatarDataUrl}" :aria-label="t(&quot;Open profile&quot;)" @click="openProfile"><img v-if="ownerAvatarDataUrl" :src="ownerAvatarDataUrl" alt=""/><template v-else>{{ownerInitials}}</template></button></div></header>
      <div v-if="connectionState==='offline'" class="offline-bar" role="status">{{ t("Offline") }}</div>
      <div class="content-scroll">
        <section v-if="activeView==='files'" class="page page-files" @dragenter.prevent="onDriveDragEnter" @dragover.prevent="onDriveDragOver" @dragleave="onDriveDragLeave" @drop.prevent="onDriveDrop">
          <details v-if="recovered.length" class="search-filter-panel"><summary>{{ t("Saved on this browser · {0} local copies", recovered.length) }}</summary><p>{{ t("These files were preserved when the drive changed. Download a copy to keep it or upload it again.") }}</p><button v-for="item in recovered" :key="item.id" class="text-button" @click="download(item)">{{ t("{0} · Download", item.name) }}</button></details>
          <div v-if="driveDropActive" class="drive-drop-overlay"><span><Upload :size="38"/></span><strong>{{ t("Drop to upload to {0}", currentFolder?.name??t("Files")) }}</strong><p>{{ t("Files upload immediately. Folder structure is preserved.") }}</p></div>
          <div class="files-topbar"><div class="files-title"><div><p class="eyebrow">{{ t("MY DRIVE") }}</p><h1>{{currentFolder?.name??t("Files")}}</h1></div><button class="local-save-status" @click="modal='info'"><ShieldCheck :size="16"/><span>{{storageStatusLabel}}</span><ChevronRight :size="14"/></button></div><div class="welcome-actions"><div class="add-action-wrap" @click.stop><button class="primary-button" @click="addMenu=!addMenu"><Plus :size="18"/>{{ t("Add") }}<ChevronDown :size="15"/></button><div v-if="addMenu" class="add-menu"><button @click="openUpload"><Upload :size="17"/>{{ t("Upload files") }}</button><button @click="modal='folder';addMenu=false"><Folder :size="17"/>{{ t("New folder") }}</button><button @click="openRequestFiles(currentFolder)"><Link2 :size="17"/>{{ t("Request files here") }}</button></div></div></div></div>
          <div ref="filesHeading" class="browser-heading compact-browser-heading" tabindex="-1"><div class="breadcrumbs"><button @click="folderId=null">{{ t("Home") }}</button><template v-for="c in crumbs" :key="c.id"><ChevronRight :size="14"/><button @click="folderId=c.id">{{c.name}}</button></template><span class="folder-count">{{ t("{0} item{1}", folderItems.length, folderItems.length===1?'':'s') }}</span></div><div class="browser-tools"><button class="icon-button" :disabled="folderLoading" :aria-label="t(&quot;Refresh this folder&quot;)" :title="t(&quot;Refresh&quot;)" @click="syncFromLeither()"><RefreshCw :size="16" :class="{'preview-spinner':folderLoading}"/></button><button class="select-mode-button" :class="{active:selectionMode}" @click="selectionMode?clearSelection():beginSelection()">{{selectionMode?t("Cancel"):t("Select")}}</button><label class="sort-control"><SlidersHorizontal :size="16"/><select v-model="sortBy" :aria-label="t(&quot;Sort files&quot;)"><option value="Recently modified">{{ t("Recently modified") }}</option><option value="Name">{{ t("Name") }}</option><option value="Size">{{ t("Size") }}</option><option value="Type">{{ t("Type") }}</option></select></label><button class="icon-button" :aria-label="sortAscending?t(&quot;Sort ascending&quot;):t(&quot;Sort descending&quot;)" :title="sortAscending?t(&quot;Ascending&quot;):t(&quot;Descending&quot;)" @click="sortAscending=!sortAscending"><ArrowUpNarrowWide v-if="sortAscending" :size="16"/><ArrowDownWideNarrow v-else :size="16"/></button><div class="view-toggle"><button :aria-label="t(&quot;Grid view&quot;)" :class="{active:viewMode==='grid'}" @click="viewMode='grid'"><Grid2X2 :size="17"/></button><button :aria-label="t(&quot;List view&quot;)" :class="{active:viewMode==='list'}" @click="viewMode='list'"><LayoutList :size="18"/></button></div></div></div>
          <FilePagination v-if="folderItems.length>25" :page="filePage" :page-size="filePageSize" :total="folderItems.length" @page="changeFilePage" @page-size="changeFilePageSize"/>
          <div v-if="selectionMode" class="selection-toolbar"><strong>{{ t("{0} selected", selectedItems.length) }}</strong><button class="text-button" @click="selectPage">{{pageSelected?t("Deselect page"):t("Select page")}}</button><span></span><button :disabled="!selectedItems.length" @click="openBatchMove"><Move :size="16"/>{{ t("Move") }}</button><button :disabled="!selectedItems.length" @click="copySelected"><Copy :size="16"/>{{ t("Copy") }}</button><button class="selection-delete" :disabled="!selectedItems.length" @click="trashSelected"><Trash2 :size="16"/>{{ t("Move to Trash") }}</button></div>
          <div v-if="folderItems.length&&viewMode==='grid'" class="file-grid"><article v-for="item in pagedFolderItems" :key="item.id" class="file-card" tabindex="0" :aria-selected="selectionMode?selectedIds.has(item.id):undefined" :class="{selected:selectionMode?selectedIds.has(item.id):selected?.id===item.id,selecting:selectionMode}" @click="handleItemClick(item)" @dblclick.stop="handleItemDoubleClick(item)" @keydown.enter="handleItemActivate(item)"><div class="thumbnail" :class="[item.accent,fileVisualClass(item.name,item.kind,item.mimeType)]" :data-file-badge="fileBadge(item.name,item.kind,item.mimeType)"><button v-if="selectionMode" class="selection-check" :class="{checked:selectedIds.has(item.id)}" :aria-label="`${selectedIds.has(item.id)?t(&quot;Deselect&quot;):t(&quot;Select&quot;)} ${item.name}`" @click.stop="toggleSelection(item)"><Check v-if="selectedIds.has(item.id)" :size="15"/></button><img v-if="thumbnailUrls[item.id]" class="content-thumbnail" :src="thumbnailUrls[item.id]" :alt="item.name"/><component :is="fileIcon(item.name,item.kind,item.mimeType)" v-else-if="['folder','pdf','file'].includes(item.kind)" :size="48"/><span v-else-if="item.kind==='image'" class="landscape-shape"></span><span v-else-if="item.kind==='audio'" class="audio-wave"><i v-for="n in 9" :key="n"></i></span><span v-if="['video','audio'].includes(item.kind)" class="media-cover-play"><Play :size="21" fill="currentColor"/></span><button v-if="!selectionMode" class="card-menu visible" :aria-label="t(&quot;More actions for {0}&quot;, item.name)" @click.stop="menuId=menuId===item.id?null:item.id"><Ellipsis :size="18"/></button></div><div v-if="!selectionMode&&menuId===item.id" class="item-action-menu card-action-menu" role="menu" @click.stop="menuId=null"><button v-if="item.kind==='folder'" @click="openFolder(item)">{{ t("Open") }}</button><button @click="openShare(item)"><Link2 :size="16"/>{{ t("Share") }}</button><button v-if="item.kind==='folder'" @click="openRequestFiles(item)"><Upload :size="16"/>{{ t("Request files") }}</button><button v-if="item.kind!=='folder'" @click="download(item)">{{ t("Download") }}</button><button @click="openRename(item)">{{ t("Rename") }}</button><button @click="openMove(item)"><Move :size="16"/>{{ t("Move") }}</button><button @click="copyItem(item)"><Copy :size="16"/>{{ t("Copy") }}</button><button class="danger-menu-item" @click="trashItem(item)"><Trash2 :size="16"/>{{ t("Move to Trash") }}</button></div><div class="file-card-copy"><strong>{{item.name}}</strong><span>{{item.size}} · {{item.protected?item.modified:t("Pending")}}</span></div><span class="status-dot" :class="item.protected?'protected':'pending'"></span></article></div>
          <div v-else-if="folderItems.length" class="file-list"><div class="file-list-head"><span>{{ t("Name") }}</span><span>{{ t("Modified") }}</span><span>{{ t("Size") }}</span><span>{{ t("Status") }}</span></div><div v-for="item in pagedFolderItems" :key="item.id" class="file-row file-row-functional" :class="{selected:selectionMode&&selectedIds.has(item.id)}"><button class="row-main-button" :aria-pressed="selectionMode?selectedIds.has(item.id):undefined" @click="handleItemClick(item)" @dblclick.stop="handleItemDoubleClick(item)" @keydown.enter="handleItemActivate(item)"><span class="row-name"><span v-if="selectionMode" class="selection-check inline" :class="{checked:selectedIds.has(item.id)}"><Check v-if="selectedIds.has(item.id)" :size="13"/></span><span class="row-icon" :class="[item.accent,fileVisualClass(item.name,item.kind,item.mimeType)]" :data-file-badge="fileBadge(item.name,item.kind,item.mimeType)"><img v-if="thumbnailUrls[item.id]" class="row-thumbnail" :src="thumbnailUrls[item.id]" :alt="item.name"/><component v-else :is="fileIcon(item.name,item.kind,item.mimeType)" :size="28"/><span v-if="['video','audio'].includes(item.kind)" class="media-cover-play compact"><Play :size="10" fill="currentColor"/></span></span><strong>{{item.name}}</strong></span><span>{{item.modified}}</span><span>{{item.size}}</span><span class="row-status">{{item.protected?t("Protected"):t("Pending")}}</span></button><button v-if="!selectionMode" class="icon-button row-more" :aria-label="t(&quot;More actions for {0}&quot;, item.name)" @click.stop="menuId=menuId===item.id?null:item.id"><MoreHorizontal :size="18"/></button><div v-if="!selectionMode&&menuId===item.id" class="item-action-menu list-menu" @click.stop="menuId=null"><button v-if="item.kind==='folder'" @click="openFolder(item)">{{ t("Open") }}</button><button @click="openShare(item)"><Link2 :size="16"/>{{ t("Share") }}</button><button v-if="item.kind==='folder'" @click="openRequestFiles(item)"><Upload :size="16"/>{{ t("Request files") }}</button><button v-if="item.kind!=='folder'" @click="download(item)">{{ t("Download") }}</button><button @click="openRename(item)">{{ t("Rename") }}</button><button @click="openMove(item)">{{ t("Move") }}</button><button @click="copyItem(item)">{{ t("Copy") }}</button><button class="danger-menu-item" @click="trashItem(item)">{{ t("Move to Trash") }}</button></div></div></div>
          <div v-else-if="folderLoading" class="empty-state roomy-empty" role="status"><RefreshCw :size="25" class="preview-spinner"/><p>{{ t("Loading this folder…") }}</p></div>
          <div v-else-if="folderLoadError" class="empty-state roomy-empty" role="status"><p>{{folderLoadError}}</p><button class="secondary-button" @click="syncFromLeither()">{{ t("Try again") }}</button></div>
          <div v-else class="empty-state roomy-empty"><span><Folder :size="25"/></span><h3>{{ t("This folder is empty") }}</h3><p>{{ t("Upload a file or create a folder.") }}</p><button class="primary-button" @click="openUpload"><Upload :size="17"/>{{ t("Upload files") }}</button></div>
          <FilePagination v-if="folderItems.length>25" :page="filePage" :page-size="filePageSize" :total="folderItems.length" @page="changeFilePage" @page-size="changeFilePageSize"/>
        </section>
        <section v-else-if="activeView==='search'" class="page inner-page"><div class="page-title-row"><div><p class="eyebrow">{{ t("FIND A FILE") }}</p><h1>{{ t("Search") }}</h1></div><button class="secondary-button" @click="filtersOpen=!filtersOpen"><SlidersHorizontal :size="17"/>{{ t("Filters") }}</button></div><label class="search-hero"><Search :size="24"/><input v-model="query" :placeholder="t(&quot;Try a name or file type&quot;)"/><button v-if="query" :aria-label="t(&quot;Clear search&quot;)" @click="query=''"><X :size="18"/></button></label><label class="field-help"><input v-model="searchContents" type="checkbox"/>{{ t("Search file contents") }}</label><p v-if="contentSearching" class="field-help" role="status">{{ t("Searching inside text files…") }}</p><div class="filter-chips"><button :class="{active:kindFilter==='all'}" @click="setKindFilter('all')">{{ t("Everything") }}</button><button :class="{active:kindFilter==='image'}" @click="setKindFilter('image')">{{ t("Photos") }}</button><button :class="{active:kindFilter==='video'}" @click="setKindFilter('video')">{{ t("Videos") }}</button><button :class="{active:kindFilter==='pdf'}" @click="setKindFilter('pdf')">{{ t("Documents") }}</button><button :class="{active:kindFilter==='audio'}" @click="setKindFilter('audio')">{{ t("Audio") }}</button></div><div v-if="filtersOpen" class="search-filter-panel"><label>{{ t("Protection") }}<select v-model="protectionFilter"><option value="all">{{ t("Any status") }}</option><option value="protected">{{ t("Protected") }}</option><option value="pending">{{ t("Pending") }}</option></select></label><label>{{ t("Sort") }}<select v-model="sortBy"><option value="Recently modified">{{ t("Recently modified") }}</option><option value="Name">{{ t("Name") }}</option><option value="Size">{{ t("Size") }}</option><option value="Type">{{ t("Type") }}</option></select></label><button class="text-button" @click="sortAscending=!sortAscending">{{sortAscending?t("Ascending"):t("Descending")}}</button><button class="text-button clear-filters" @click="resetFilters">{{ t("Clear filters") }}</button></div><p v-if="searchLoading" role="status">{{ t("Loading files for search…") }}</p><div class="results-heading"><h2>{{query?t("{0} results", searchItems.length):t("Suggested from your drive")}}</h2></div><div class="search-results"><button v-for="item in searchItems" :key="item.id" class="search-result" @click="item.kind==='folder'?openFolder(item):openPreview(item)"><span class="result-thumb" :class="[item.accent,fileVisualClass(item.name,item.kind,item.mimeType)]" :data-file-badge="fileBadge(item.name,item.kind,item.mimeType)"><img v-if="thumbnailUrls[item.id]" :src="thumbnailUrls[item.id]" :alt="item.name"/><component v-else :is="fileIcon(item.name,item.kind,item.mimeType)" :size="28"/><span v-if="['video','audio'].includes(item.kind)" class="media-cover-play compact"><Play :size="10" fill="currentColor"/></span></span><span class="result-copy"><strong>{{item.name}}</strong><small>{{item.detail}}</small></span><ChevronRight :size="17"/></button><div v-if="!searchItems.length&&!searchLoading" class="empty-state"><h3>{{ t("No files found") }}</h3><p>{{ t("Try another name or filter.") }}</p></div></div></section>
        <section v-else-if="activeView==='transfers'" class="page inner-page"><div class="page-title-row"><div><p class="eyebrow">{{ t("ACTIVITY") }}</p><h1>{{ t("Transfers") }}</h1><p>{{ t("Only uploads performed in this browser appear here.") }}</p></div><button class="secondary-button" :disabled="!failedTransfers.length" @click="retry"><Upload :size="17"/>{{ t("Upload failed file again") }}</button></div><div class="panel transfer-panel"><div class="panel-heading"><h2>{{ t("In progress") }}</h2><span>{{activeTransfers.length?t("{0} active", activeTransfers.length):t("Idle")}}</span></div><article v-for="transfer in activeTransfers" :key="transfer.id" class="transfer-row compact"><span class="transfer-type" :class="[accent(transfer.kind),fileVisualClass(transfer.name,transfer.kind)]" :data-file-badge="fileBadge(transfer.name,transfer.kind)"><component :is="fileIcon(transfer.name,transfer.kind)" :size="25"/></span><div class="transfer-main"><div><strong>{{transfer.name}}</strong><span>{{transfer.detail}}</span></div><div class="progress-track"><span :style="{width:`${transfer.progress}%`}"></span></div><small>{{transfer.progress}}%</small></div><button v-if="!transfer.saving" class="text-button" :aria-label="t(&quot;Cancel {0}&quot;, transfer.name)" @click="cancelUpload(transfer.id)">{{ t("Cancel") }}</button></article><div v-if="!activeTransfers.length" class="empty-state"><h3>{{ t("Nothing is being transferred") }}</h3><p>{{ t("New uploads will appear here while they are being saved.") }}</p></div></div><div v-if="failedTransfers.length" class="panel transfer-panel completed-panel"><div class="panel-heading"><h2>{{ t("Needs attention") }}</h2></div><article v-for="transfer in failedTransfers" :key="transfer.id" class="transfer-row compact"><span class="transfer-type" :class="[accent(transfer.kind),fileVisualClass(transfer.name,transfer.kind)]" :data-file-badge="fileBadge(transfer.name,transfer.kind)"><component :is="fileIcon(transfer.name,transfer.kind)" :size="25"/></span><div class="transfer-main"><strong>{{transfer.name}}</strong><span>{{transfer.detail}}</span></div><button class="text-button" @click="retry">{{ t("Choose again") }}</button><button class="icon-button" :aria-label="t(&quot;Remove transfer record&quot;)" @click="removeTransfer(transfer)"><X :size="17"/></button></article></div><div class="panel transfer-panel completed-panel"><div class="panel-heading"><h2>{{ t("Completed") }}</h2><button :disabled="!completeTransfers.length" @click="clearCompleted">{{ t("Clear history") }}</button></div><article v-for="transfer in completeTransfers" :key="transfer.id" class="transfer-row compact"><span class="transfer-type" :class="[accent(transfer.kind),fileVisualClass(transfer.name,transfer.kind)]" :data-file-badge="fileBadge(transfer.name,transfer.kind)"><component :is="fileIcon(transfer.name,transfer.kind)" :size="25"/></span><div class="transfer-main"><strong>{{transfer.name}}</strong><span>{{transfer.detail}}</span></div><Check :size="17"/></article><div v-if="!completeTransfers.length" class="empty-state compact-empty"><p>{{ t("No completed uploads in this browser.") }}</p></div></div></section>
        <section v-else-if="activeView==='synced'" class="page inner-page">
          <div class="page-title-row synced-heading"><div><p class="eyebrow">{{ t("DEVICE BACKUPS") }}</p><h1>{{syncedTab==='trash'?t("Backup trash"):syncedPath?syncedTitle:t("Synced")}}</h1><p>{{ t("Copies your devices saved to this node. Turn on Auto sync on your phone to add more.") }}</p></div><div class="view-toggle view-toggle-text"><button :class="{active:syncedTab==='apps'}" @click="showSyncedApps">{{ t("Backups") }}</button><button :class="{active:syncedTab==='trash'}" @click="syncedTab='trash';syncedPath='';void loadSynced()">{{ t("Backup trash") }}</button></div></div>
          <p v-if="syncedError" class="capacity-error" role="alert">{{syncedError}}</p>
          <template v-if="syncedTab==='trash'">
            <div class="page-title-row"><span></span><button class="danger-quiet" :disabled="syncedBusy||!backupTrash.length" @click="emptyBackupTrash"><Trash2 :size="17"/>{{ t("Empty backup trash") }}</button></div>
            <div class="panel trash-panel"><div class="file-list-head"><span>{{ t("Name") }}</span><span>{{ t("From") }}</span><span>{{ t("Size") }}</span><span></span></div><div v-for="object in backupTrash" :key="object.trash_path||object.path" class="trash-row"><span class="row-name"><span class="row-icon" :class="fileVisualClass(object.display_name,remoteKind(object.kind),object.media_type)" :data-file-badge="fileBadge(object.display_name,remoteKind(object.kind),object.media_type)"><component :is="fileIcon(object.display_name,remoteKind(object.kind),object.media_type)" :size="23"/></span><span><strong>{{object.display_name}}</strong></span></span><span>{{object.original_path||object.path}}</span><span>{{object.kind==='folder'?t("Folder"):formatSize(Number(object.plaintext_size)||0)}}</span><span class="trash-actions"><button :disabled="syncedBusy" @click="restoreBackup(object)"><ArchiveRestore :size="16"/>{{ t("Restore") }}</button><button class="danger-text-button" :disabled="syncedBusy" @click="purgeBackup(object)">{{ t("Delete forever") }}</button></span></div><div v-if="!backupTrash.length&&!syncedLoading" class="empty-state"><h3>{{ t("Backup trash is empty") }}</h3></div></div>
          </template>
          <template v-else-if="!syncedPath">
            <div v-if="syncedLoading&&!syncedFolders.length" class="empty-state roomy-empty" role="status"><RefreshCw :size="25" class="preview-spinner"/><p>{{ t("Loading your backups…") }}</p></div>
            <div v-for="app in syncedApps" :key="app.directory" class="panel transfer-panel"><div class="panel-heading"><h2>{{app.name}}</h2><span>{{app.archives.length?t("{0} backup folder{1}", app.archives.length, app.archives.length===1?'':'s'):t("No backups listed")}}</span></div><div v-if="app.archives.length" class="file-list"><div class="file-list-head"><span>{{ t("Name") }}</span><span>{{ t("Last synced") }}</span><span>{{ t("Size") }}</span><span></span></div><div v-for="archive in app.archives" :key="archive.path" class="file-row file-row-functional"><button class="row-main-button" @click="openSyncedArchive(archive.path,app.name)"><span class="row-name"><span class="row-icon" :class="fileVisualClass(syncedDeviceName(archive.deviceRoot),'folder')" :data-file-badge="fileBadge(syncedDeviceName(archive.deviceRoot),'folder')"><component :is="fileIcon(syncedDeviceName(archive.deviceRoot),'folder')" :size="28"/></span><strong>{{syncedDeviceName(archive.deviceRoot)}}</strong><small v-if="archive.legacy" class="row-note">{{ t("Earlier backup · iOS/{0}", app.name) }}</small></span><span>{{archive.modifiedAt?shortDate(archive.modifiedAt):'—'}}</span><span>{{archive.size?formatSize(archive.size):'—'}}</span><span class="row-status"></span></button><button class="icon-button row-more" :aria-label="t(&quot;More actions for {0}&quot;, syncedDeviceName(archive.deviceRoot))" @click.stop="menuId=menuId===`synced:${archive.path}`?null:`synced:${archive.path}`"><Ellipsis :size="18"/></button><div v-if="menuId===`synced:${archive.path}`" class="item-action-menu" role="menu" @click.stop="menuId=null"><button class="danger-menu-item" :disabled="syncedBusy" @click="deleteBackupFolder(archive)"><Trash2 :size="16"/>{{ t("Move to Trash") }}</button></div></div></div><div v-if="!app.archives.length" class="empty-state compact-empty"><p>{{ t("Turn on {0} in Auto sync on your phone to copy it here.", app.name) }}</p></div></div>
          </template>
          <template v-else>
            <div class="breadcrumbs"><button @click="showSyncedApps">{{ t("Synced") }}</button><ChevronRight :size="14"/><button v-if="syncedParent" @click="openSynced(syncedParent)">{{ t("Up") }}</button><span class="folder-count">{{syncedPath}}</span><span class="view-toggle"><button :aria-label="t(&quot;Grid view&quot;)" :class="{active:viewMode==='grid'}" @click="viewMode='grid'"><Grid2X2 :size="17"/></button><button :aria-label="t(&quot;List view&quot;)" :class="{active:viewMode==='list'}" @click="viewMode='list'"><LayoutList :size="18"/></button></span></div>
            <div v-if="syncedListing" class="empty-state roomy-empty" role="status"><RefreshCw :size="25" class="preview-spinner"/><p>{{ t("Loading this backup folder…") }}</p></div>
            <div v-else-if="!syncedObjects.length" class="empty-state"><h3>{{ t("This folder is empty") }}</h3></div>
            <div v-else-if="viewMode==='grid'" class="file-grid"><article v-for="object in syncedObjects" :key="object.path" class="file-card" tabindex="0" @click="openBackupObject(object)" @keydown.enter="openBackupObject(object)"><div class="thumbnail" :class="fileVisualClass(object.display_name,remoteKind(object.kind),object.media_type)" :data-file-badge="fileBadge(object.display_name,remoteKind(object.kind),object.media_type)"><img v-if="syncedThumbs[object.path]" class="content-thumbnail" :src="syncedThumbs[object.path]" :alt="object.display_name"/><component v-else :is="fileIcon(object.display_name,remoteKind(object.kind),object.media_type)" :size="48"/><span v-if="['video','audio'].includes(remoteKind(object.kind))" class="media-cover-play"><Play :size="21" fill="currentColor"/></span><button class="card-menu visible" :aria-label="t(&quot;More actions for {0}&quot;, object.display_name)" @click.stop="menuId=menuId===`backup:${object.path}`?null:`backup:${object.path}`"><Ellipsis :size="18"/></button></div><div v-if="menuId===`backup:${object.path}`" class="item-action-menu card-action-menu" role="menu" @click.stop="menuId=null"><button v-if="object.kind==='folder'" @click="openBackupObject(object)">{{ t("Open") }}</button><button v-if="object.kind!=='folder'" :disabled="syncedBusy" @click="downloadBackup(object)"><Download :size="16"/>{{ t("Download") }}</button><button :disabled="syncedBusy" @click="copyBackup(object)"><Copy :size="16"/>{{ t("Copy to My files") }}</button><button class="danger-menu-item" :disabled="syncedBusy" @click="trashBackup(object)"><Trash2 :size="16"/>{{ t("Move to Trash") }}</button></div><div class="file-card-copy"><strong>{{object.display_name}}</strong><span>{{object.kind==='folder'?t("Folder"):formatSize(Number(object.plaintext_size)||0)}}</span></div></article></div>
            <div v-else class="file-list"><div class="file-list-head"><span>{{ t("Name") }}</span><span>{{ t("Modified") }}</span><span>{{ t("Size") }}</span><span></span></div><div v-for="object in syncedObjects" :key="object.path" class="file-row file-row-functional"><button class="row-main-button" @click="openBackupObject(object)"><span class="row-name"><span class="row-icon" :class="fileVisualClass(object.display_name,remoteKind(object.kind),object.media_type)" :data-file-badge="fileBadge(object.display_name,remoteKind(object.kind),object.media_type)"><img v-if="syncedThumbs[object.path]" class="row-thumbnail" :src="syncedThumbs[object.path]" :alt="object.display_name"/><component v-else :is="fileIcon(object.display_name,remoteKind(object.kind),object.media_type)" :size="28"/><span v-if="['video','audio'].includes(remoteKind(object.kind))" class="media-cover-play compact"><Play :size="10" fill="currentColor"/></span></span><strong>{{object.display_name}}</strong></span><span>{{object.modified_at?new Date(object.modified_at).toLocaleDateString(language):'—'}}</span><span>{{object.kind==='folder'?t("Folder"):formatSize(Number(object.plaintext_size)||0)}}</span><span class="row-status"></span></button><button class="icon-button row-more" :aria-label="t(&quot;More actions for {0}&quot;, object.display_name)" @click.stop="menuId=menuId===`backup:${object.path}`?null:`backup:${object.path}`"><Ellipsis :size="18"/></button><div v-if="menuId===`backup:${object.path}`" class="item-action-menu" role="menu" @click.stop="menuId=null"><button v-if="object.kind!=='folder'" :disabled="syncedBusy" @click="downloadBackup(object)"><Download :size="16"/>{{ t("Download") }}</button><button :disabled="syncedBusy" @click="copyBackup(object)"><Copy :size="16"/>{{ t("Copy to My files") }}</button><button class="danger-menu-item" :disabled="syncedBusy" @click="trashBackup(object)"><Trash2 :size="16"/>{{ t("Move to Trash") }}</button></div></div></div>
          </template>
        </section>
        <section v-else-if="activeView==='sharing'" class="page inner-page sharing-page">
          <div class="page-title-row"><div><p class="eyebrow">{{ t("OUTSIDE YOUR DRIVE") }}</p><h1>{{ t("Sharing") }}</h1><p>{{ t("Files people send you, and the links you give out.") }}</p></div><div class="sharing-actions"><button class="icon-button" :disabled="sharesLoading" :aria-label="t(&quot;Refresh&quot;)" :title="t(&quot;Refresh&quot;)" @click="loadShares();loadPendingDeliveries()"><RefreshCw :size="17" :class="{'preview-spinner':sharesLoading}"/></button><button class="primary-button" @click="openRequestFiles(null)"><Upload :size="16"/>{{ t("Request files") }}</button></div></div>
          <div class="sharing-layout">
            <div class="sharing-main">
              <!-- What other people sent over your request links, before it reaches your drive. -->
              <section class="panel sharing-panel">
                <header class="sharing-panel-head"><h2>{{ t("Needs your approval") }}</h2><span v-if="pendingDeliveries.length" class="count-pill">{{pendingDeliveries.length}}</span></header>
                <p v-if="!pendingDeliveries.length" class="sharing-empty">{{ t("Nothing to approve. Files sent over your request links wait here until you keep or discard them.") }}</p>
                <article v-for="delivery in pendingDeliveries" :key="delivery.pending_path" class="sharing-row sharing-row-delivery"><span class="row-icon" :class="[accent(delivery.kind as Kind),fileVisualClass(delivery.display_name,delivery.kind as Kind)]" :data-file-badge="fileBadge(delivery.display_name,delivery.kind as Kind)"><component :is="fileIcon(delivery.display_name,delivery.kind as Kind)" :size="22"/></span><div class="sharing-row-main"><strong :title="delivery.display_name">{{delivery.display_name}}</strong><span>{{ t("{0} · to {1}", formatSize(delivery.plaintext_size), delivery.destination==='/'?t("Files"):delivery.destination||t("a removed link")) }}<template v-if="delivery.discard_at">{{ t("· discarded {0} unless kept", shortDate(delivery.discard_at*1000)) }}</template></span></div><div class="sharing-row-actions"><button class="secondary-button compact-button" :disabled="!!pendingBusy" @click="acceptDelivery(delivery)"><Check :size="15"/>{{ t("Keep") }}</button><button class="icon-button danger-icon" :aria-label="t(&quot;Discard this file&quot;)" :title="t(&quot;Discard&quot;)" :disabled="!!pendingBusy" @click="rejectDelivery(delivery)"><Trash2 :size="16"/></button></div></article>
              </section>
              <!-- Request links: ways for others to send files in, not links to your files. -->
              <section class="panel sharing-panel">
                <header class="sharing-panel-head"><h2>{{ t("Request links") }}</h2><span v-if="requestLinks.length" class="count-pill">{{requestLinks.length}}</span></header>
                <p class="sharing-hint">{{ t("Someone without LifeDrive can send files into one folder. Always password protected.") }}</p>
                <p v-if="!requestLinks.length&&!sharesLoading" class="sharing-empty">{{ t("No request links. Use Request files to make one.") }}</p>
                <article v-for="share in requestLinks" :key="share.token" class="sharing-row"><span class="sharing-link-icon"><Upload :size="18"/></span><div class="sharing-row-main"><strong :title="shareTitle(share)">{{shareTitle(share)}}</strong><span>{{ t("{0} of {1} files · expires {2}", share.viewers_used, share.max_viewers, shortDate(share.expires_at)) }}<template v-if="share.exhausted">{{ t("· used up") }}</template></span></div><button class="sharing-url" :title="t(&quot;Copy {0}&quot;, shareLinkFor(share.token))" @click="copyShareLink(share)"><code>{{shareLinkFor(share.token)}}</code><Copy :size="14"/></button><div class="sharing-row-actions"><button class="icon-button danger-icon" :aria-label="t(&quot;Revoke this link&quot;)" :title="t(&quot;Revoke&quot;)" @click="revokeShare(share)"><X :size="17"/></button></div></article>
              </section>
              <section class="panel sharing-panel">
                <header class="sharing-panel-head"><h2>{{ t("Links you shared") }}</h2><span v-if="fileLinks.length" class="count-pill">{{fileLinks.length}}</span></header>
                <p v-if="!fileLinks.length&&!sharesLoading" class="sharing-empty">{{ t("No links yet. Open a file’s menu and choose Share.") }}</p>
                <article v-for="share in fileLinks" :key="share.token" class="sharing-row"><span class="sharing-link-icon"><Link2 :size="18"/></span><div class="sharing-row-main"><strong :title="share.path">{{shareTitle(share)}}</strong><span>{{ t("{0} of {1} opens · expires {2}", share.viewers_used, share.max_viewers, shortDate(share.expires_at)) }}<template v-if="share.password_protected">{{ t("· password") }}</template><template v-if="share.exhausted">{{ t("· used up") }}</template></span></div><button class="sharing-url" :title="t(&quot;Copy {0}&quot;, shareLinkFor(share.token))" @click="copyShareLink(share)"><code>{{shareLinkFor(share.token)}}</code><Copy :size="14"/></button><div class="sharing-row-actions"><button class="icon-button danger-icon" :aria-label="t(&quot;Revoke this link&quot;)" :title="t(&quot;Revoke&quot;)" @click="revokeShare(share)"><X :size="17"/></button></div></article>
              </section>
            </div>
            <!-- Rarely used, so it sits beside the lists instead of above them. -->
            <aside class="panel sharing-panel sharing-receive">
              <header class="sharing-panel-head"><h2>{{ t("Open a shared link") }}</h2></header>
              <p class="sharing-hint">{{ t("Save a file someone shared with you to your node.") }}</p>
              <form class="sharing-receive-form" @submit.prevent="openReceivedLink">
                <input v-model="receivedLinkText" spellcheck="false" autocomplete="off" :aria-label="t(&quot;Shared link&quot;)" placeholder="http://drive.lepan.org/?n=…#share=…"/>
                <input v-if="receiveNeedsPassword" v-model="receivePassword" type="password" autocomplete="off" :aria-label="t(&quot;Share password&quot;)" :placeholder="t(&quot;Share password&quot;)"/>
                <button class="secondary-button" type="submit" :disabled="receiveBusy||!receivedLinkText.trim()">{{receiveBusy&&!receivedFile?t("Opening…"):t("Open link")}}</button>
              </form>
              <template v-if="receivedFile">
                <label class="field-label sharing-save-name">{{ t("Save as") }}<input v-model="receiveSaveName" :disabled="receiveBusy||receivePinned"/></label>
                <button class="primary-button sharing-save" :disabled="receiveBusy||receivePinned||!receiveSaveName.trim()" @click="saveReceivedFile">{{receivePinned?t("Saved on your node"):receiveBusy?t("Saving…"):t("Save on my node")}}</button>
                <p class="sharing-hint">{{ t("Pins the file on your node and adds it to Files.") }}</p>
              </template>
              <p v-if="receiveError" class="capacity-error" role="alert">{{receiveError}}</p>
            </aside>
          </div>
        </section>
        <section v-else-if="activeView==='trash'" class="page inner-page"><div class="page-title-row"><div><p class="eyebrow">{{ t("RECOVERY") }}</p><h1>{{ t("Trash") }}</h1><p>{{ t("Restore an item or remove it permanently.") }}</p></div><button class="danger-quiet" :disabled="!trashItems.length" @click="emptyTrash"><Trash2 :size="17"/>{{ t("Empty trash") }}</button></div><div class="notice-card"><Info :size="18"/>{{ t("Permanent deletion cannot be undone.") }}</div><div class="panel trash-panel"><div class="file-list-head"><span>{{ t("Name") }}</span><span>{{ t("Deleted") }}</span><span>{{ t("Size") }}</span><span></span></div><div v-for="item in trashItems" :key="item.id" class="trash-row"><span class="row-name"><span class="row-icon" :class="[item.accent,fileVisualClass(item.name,item.kind,item.mimeType)]" :data-file-badge="fileBadge(item.name,item.kind,item.mimeType)"><component :is="fileIcon(item.name,item.kind,item.mimeType)" :size="23"/></span><span><strong>{{item.name}}</strong><small>{{item.detail}}</small></span></span><span>{{item.modified}}</span><span>{{item.size}}</span><span class="trash-actions"><button @click="restore(item)"><ArchiveRestore :size="16"/>{{ t("Restore") }}</button><button class="danger-text-button" @click="deleteForever(item)">{{ t("Delete forever") }}</button></span></div><div v-if="!trashItems.length" class="empty-state"><h3>{{ t("Trash is empty") }}</h3></div></div></section>
        <section v-else class="page inner-page settings-page">
          <div class="page-title-row"><div><p class="eyebrow">{{ t("YOUR LIFEDRIVE") }}</p><h1>{{ t("Settings") }}</h1><p>{{ t("See how much space you are using and choose a storage limit.") }}</p></div></div>
          <section class="panel storage-settings-panel">
            <div class="storage-overview">
              <div class="storage-overview-copy">
                <p class="eyebrow">{{ t("STORAGE") }}</p>
                <h2>{{storageSettings?`${formatSize(serverUsedBytes)} used`:t("{0} in files", formatSize(usedBytes))}}</h2>
                <p>
                  <template v-if="storageSettings">{{ t("{0} total ·", storageSettings.storage_max) }} </template>{{ t("{0} in LifeDrive files · {1} item{2}", formatSize(usedBytes), items.filter(i=>!i.trashedAt).length, items.filter(i=>!i.trashedAt).length===1?'':'s') }}
                </p>
              </div>
              <div class="storage-usage-ring" :style="{background:`conic-gradient(var(--terracotta) 0 ${Math.max(storageUsagePercent,1)}%, #e8e5dd ${Math.max(storageUsagePercent,1)}% 100%)`}">
                <div><strong>{{storageSettings?`${Math.round(storageUsagePercent)}%`:items.filter(i=>!i.trashedAt).length}}</strong><small>{{storageSettings?t("used"):t("items")}}</small></div>
              </div>
            </div>
            <div v-if="storageSettings" class="capacity-summary">
              <div><strong>{{ t("{0} used", formatSize(serverUsedBytes)) }}</strong><span>{{ t("{0} limit", storageSettings.storage_max) }}</span></div>
              <div class="capacity-track"><span :style="{width:`${storageUsagePercent}%`}"></span></div>
            </div>
            <div v-if="pairedBinding?.administrator||demoMode" class="storage-limit-section">
              <div class="storage-limit-heading"><div><p class="eyebrow">{{ t("STORAGE LIMIT") }}</p><h3>{{ t("Maximum storage") }}</h3></div><span v-if="storageSettings">{{storageSettings.storage_max}}</span></div>
              <div class="capacity-form">
                <label><span>{{ t("Limit") }}</span><div><input v-model="storageLimitGb" inputmode="numeric" pattern="[0-9]*" :aria-label="t(&quot;Maximum storage in gigabytes&quot;)"/><strong>{{ t("GB") }}</strong></div></label>
                <button class="primary-button" :disabled="storageBusy||!storageLimitGb" @click="saveStorageLimit"><RefreshCw v-if="storageBusy" class="preview-spinner" :size="16"/>{{storageSaving?t("Saving…"):storageBusy?t("Loading…"):t("Save limit")}}</button>
              </div>
              <p class="capacity-note"><Info :size="17"/><span>{{ t("This limit includes LifeDrive and any other data saved on this server.") }}</span></p>
              <p v-if="storageRestartRequired" class="capacity-restart"><Check :size="17"/>{{ t("Saved. Restart the server to use the new limit.") }}</p>
              <p v-if="storageError" class="capacity-error">{{storageError}}</p>
            </div>
            <div class="settings-technical-link"><button class="text-button" @click="modal='info'"><Info :size="16"/>{{ t("View technical details") }}<ChevronRight :size="15"/></button></div>
          </section>
          <section class="panel transfer-panel">
            <div class="panel-heading"><h2>{{ t("My devices") }}</h2><span>{{devicesLoading?t("Loading…"):`${devices.filter(row=>row.state==='active').length} active`}}</span></div>
            <p class="field-help">{{ t("Pair your own devices with your drive, or invite another person to create their own private drive on this node. To pair another browser, use My devices → Pair a browser on your phone.") }}</p>
            <div class="modal-footer"><button class="secondary-button" :disabled="deviceBusy" @click="inviteDevice('devices.invite')">{{ t("Pair another device") }}</button><button v-if="pairedBinding?.administrator" class="secondary-button" :disabled="deviceBusy" @click="inviteDevice('household.invite')">{{ t("Invite another user") }}</button></div>
            <p v-if="devicesError" class="capacity-error" role="alert">{{devicesError}}</p>
            <article v-for="row in pendingDevices" :key="row.request_id" class="transfer-row compact"><span class="transfer-type"><ShieldCheck :size="22"/></span><div class="transfer-main"><strong>{{ t("{0} is waiting for approval", row.label||t("New device")) }}</strong><span>{{ t("Match code:") }}<code>{{row.verification_code}}</code></span></div><button class="text-button" :disabled="deviceBusy" @click="approveDevice(row)">{{ t("Approve this device") }}</button></article>
            <article v-for="row in currentDevices" :key="row.id" class="transfer-row compact"><span class="transfer-type"><Wifi :size="22"/></span><div class="transfer-main"><strong>{{row.label||t("Device")}}<template v-if="row.id===pairedBinding?.device_id">{{ t("· This device") }}</template></strong><span>{{row.platform}} · {{t(row.state)}}<template v-if="row.last_seen">{{ t("· last active {0}", new Date(row.last_seen*1000).toLocaleString(language)) }}</template></span></div><template v-if="row.state==='active'"><button v-if="pairedBinding?.manage_devices||row.id===pairedBinding?.device_id" class="text-button" :disabled="deviceBusy" @click="renameDevice(row)">{{ t("Rename") }}</button><button v-if="pairedBinding?.manage_devices&&!row.manage_devices" class="text-button" :disabled="deviceBusy" @click="manageDevice('devices.promote',{device_id:row.id})">{{ t("Allow device management") }}</button><button v-if="pairedBinding?.manage_devices" class="danger-text-button" :disabled="deviceBusy" @click="removeDevice(row)">{{ t("Remove access") }}</button></template><button v-else-if="pairedBinding?.manage_devices" class="text-button" :disabled="deviceBusy" @click="forgetDevice(row)">{{ t("Forget") }}</button></article>
            <template v-if="members.length"><div class="panel-heading"><h2>{{ t("People on this node") }}</h2></div><article v-for="member in members" :key="member.user_id" class="member-row"><div class="transfer-main"><strong>{{member.display_name||t("Member")}}</strong><span>{{t(member.state)}}{{member.administrator?t(" · administrator"):""}}</span></div></article></template>
          </section>
        </section>
      </div>
    </main>
    <aside v-if="selected" class="details-drawer" :aria-label="t(&quot;File details&quot;)"><div class="drawer-header"><span>{{ t("Details") }}</span><button class="icon-button" :aria-label="t(&quot;Close details&quot;)" @click="selected=null"><X :size="19"/></button></div><div class="detail-preview" :class="[selected.accent,fileVisualClass(selected.name,selected.kind,selected.mimeType)]" :data-file-badge="fileBadge(selected.name,selected.kind,selected.mimeType)"><img v-if="thumbnailUrls[selected.id]" :src="thumbnailUrls[selected.id]" :alt="selected.name"/><component v-else :is="fileIcon(selected.name,selected.kind,selected.mimeType)" :size="68"/><span v-if="['video','audio'].includes(selected.kind)" class="media-cover-play large"><Play :size="25" fill="currentColor"/></span></div><div class="drawer-body"><div class="detail-title"><component :is="fileIcon(selected.name,selected.kind,selected.mimeType)" :size="22"/><h2>{{selected.name}}</h2></div><p>{{selected.detail}}</p><div class="drawer-actions"><button v-if="selected.kind==='folder'" @click="openFolder(selected)"><Folder :size="17"/>{{ t("Open") }}</button><button v-else @click="openPreview(selected)"><Play :size="17"/>{{ t("Preview") }}</button><button v-if="selected.kind!=='folder'" @click="download(selected)"><Download :size="17"/>{{ t("Download") }}</button><button @click="openShare(selected)"><Link2 :size="17"/>{{ t("Share") }}</button><button :aria-label="t(&quot;More file actions&quot;)" @click.stop="menuId=menuId===selected.id?null:selected.id"><MoreHorizontal :size="17"/></button></div><div v-if="menuId===selected.id" class="drawer-action-list" @click.stop="menuId=null"><button @click="openRename(selected)">{{ t("Rename") }}</button><button @click="openMove(selected)">{{ t("Move") }}</button><button @click="copyItem(selected)">{{ t("Copy") }}</button><button class="danger-menu-item" @click="trashItem(selected)">{{ t("Move to Trash") }}</button></div><dl><div><dt>{{ t("Kind") }}</dt><dd>{{t(selected.kind)}}</dd></div><div><dt>{{ t("Size") }}</dt><dd>{{selected.size}}</dd></div><div><dt>{{ t("Modified") }}</dt><dd>{{selected.modified}}</dd></div><div><dt>{{ t("Location") }}</dt><dd>{{itemLocation(selected)}}</dd></div></dl><button class="advanced-button" @click="modal='info'">{{ t("Advanced details") }}<ChevronDown :size="15"/></button></div></aside>

    <div v-if="modal" class="modal-backdrop" :class="{'preview-backdrop':modal==='preview'||modal==='backupPreview'}" @click.self="modal=null">
      <section v-if="modal==='preview'" class="preview-modal" role="dialog" aria-modal="true" :aria-label="t(&quot;Preview {0}&quot;, modalItem?.name??t('file'))">
        <header class="preview-header"><div><small>{{t(modalItem?.kind??"file")}} · {{modalItem?.size}}</small><h2>{{modalItem?.name}}</h2></div><div class="preview-header-actions"><button class="preview-action" @click="previewDetails"><Info :size="18"/>{{ t("Details") }}</button><button v-if="modalItem" class="preview-action" @click="download(modalItem)"><Download :size="18"/>{{ t("Download") }}</button><button v-if="modalItem" class="preview-action preview-more" :aria-label="t(&quot;More actions for {0}&quot;, modalItem.name)" @click.stop="menuId=menuId===modalItem.id?null:modalItem.id"><MoreHorizontal :size="20"/></button><div v-if="modalItem&&menuId===modalItem.id" class="item-action-menu preview-action-menu" @click.stop="menuId=null"><button @click="openShare(modalItem)"><Link2 :size="16"/>{{ t("Share") }}</button><button @click="openRename(modalItem)">{{ t("Rename") }}</button><button @click="openMove(modalItem)"><Move :size="16"/>{{ t("Move") }}</button><button @click="copyItem(modalItem)"><Copy :size="16"/>{{ t("Copy") }}</button><button class="danger-menu-item" @click="trashFromPreview"><Trash2 :size="16"/>{{ t("Delete — move to Trash") }}</button></div><button class="preview-close" :aria-label="t(&quot;Close preview&quot;)" @click="modal=null"><X :size="23"/></button></div></header>
        <div class="preview-stage">
          <div v-if="previewLoading&&!previewPoster(modalItem)" class="preview-placeholder"><RefreshCw class="preview-spinner" :size="32"/><strong>{{ t("Opening preview…") }}</strong></div>
          <div v-else-if="previewError" class="preview-placeholder" role="alert"><FileVideo v-if="modalItem?.kind==='video'" :size="84"/><FileIcon v-else :size="84"/><h3>{{modalItem?.name}}</h3><p>{{previewError}}</p><button v-if="modalItem" class="preview-download" @click="openPreview(modalItem)"><RefreshCw :size="18"/>{{ t("Try again") }}</button><button v-if="modalItem" class="preview-download" @click="download(modalItem)"><Download :size="18"/>{{ t("Download file") }}</button></div>
          <img v-else-if="modalItem?.kind==='image'&&(previewUrl||previewPoster(modalItem))" :key="`image:${previewRun}`" :data-preview-run="previewRun" class="preview-image" :src="previewUrl||previewPoster(modalItem)" :alt="modalItem.name" @load="previewMediaLoaded"/>
          <!-- Native controls include a loading spinner; show them once our loading overlay clears. -->
          <video v-else-if="modalItem?.kind==='video'&&(previewUrl||previewPoster(modalItem))" :key="`video:${previewRun}`" :data-preview-run="previewRun" class="preview-video" :src="previewUrl||undefined" :poster="previewPoster(modalItem)||undefined" :controls="!videoLoading" autoplay @loadstart="videoLoading=true" @waiting="videoLoading=true" @stalled="videoLoading=true" @playing="videoLoading=false;previewMediaLoaded($event)" @canplay="videoLoading=false" @error="previewUrl&&mediaUnavailable($event)"></video>
          <div v-else-if="modalItem?.kind==='audio'&&previewUrl" class="preview-audio"><span :class="modalItem.accent"><FileAudio :size="54"/></span><h3>{{modalItem.name}}</h3><audio :src="previewUrl" controls autoplay></audio></div>
          <iframe v-else-if="modalItem?.kind==='pdf'&&previewUrl" class="preview-pdf" :src="previewUrl" :title="modalItem.name"></iframe>
          <pre v-else-if="previewText!==null" class="preview-text">{{previewText}}</pre>
          <div v-else class="preview-placeholder" :class="[modalItem?.accent,fileVisualClass(modalItem?.name??'',modalItem?.kind??'file',modalItem?.mimeType)]" :data-file-badge="fileBadge(modalItem?.name??'',modalItem?.kind??'file',modalItem?.mimeType)"><component :is="fileIcon(modalItem?.name??'',modalItem?.kind??'file',modalItem?.mimeType)" :size="84"/><h3>{{modalItem?.name}}</h3><p v-if="modalItem?.demo">{{ t("This sample shows how the preview opens. Its original file bytes are not stored in the demo.") }}</p><p v-else>{{ t("This file type does not have a browser preview. You can download it to open it in another app.") }}</p><button v-if="modalItem" class="preview-download" @click="download(modalItem)"><Download :size="18"/>{{ t("Download file") }}</button></div>
          <div v-if="videoLoading&&!previewError&&modalItem?.kind==='video'&&(previewUrl||previewPoster(modalItem))" class="preview-video-loading" role="status" :aria-label="t(&quot;Loading video&quot;)"><RefreshCw class="preview-spinner" :size="32"/></div>
          <button v-if="previewItems.length>1" class="preview-nav preview-previous" :aria-label="t(&quot;Previous file&quot;)" @click="navigatePreview(-1)"><ArrowLeft :size="24"/></button><button v-if="previewItems.length>1" class="preview-nav preview-next" :aria-label="t(&quot;Next file&quot;)" @click="navigatePreview(1)"><ArrowRight :size="24"/></button>
        </div>
        <footer class="preview-footer"><span>{{ t("{0} of {1} in {2}", previewItems.findIndex(item=>item.id===modalItem?.id)+1, previewItems.length, modalItem?itemLocation(modalItem):t("Home")) }}</span><span>{{ t("← → to browse · Esc to close") }}</span></footer>
      </section>
      <section v-else-if="modal==='backupPreview'" class="preview-modal" role="dialog" aria-modal="true" :aria-label="t(&quot;Preview {0}&quot;, backupPreview?.display_name??t('file'))">
        <header class="preview-header"><div><small>{{ t("Backup · {0}", formatSize(Number(backupPreview?.plaintext_size)||0)) }}</small><h2>{{backupPreview?.display_name}}</h2></div><div class="preview-header-actions"><button v-if="backupPreview" class="preview-action" :disabled="syncedBusy" @click="downloadBackup(backupPreview)"><Download :size="18"/>{{ t("Download") }}</button><button v-if="backupPreview" class="preview-action" :disabled="syncedBusy" @click="copyBackup(backupPreview)"><Copy :size="18"/>{{ t("Copy to My files") }}</button><button class="preview-close" :aria-label="t(&quot;Close preview&quot;)" @click="modal=null"><X :size="23"/></button></div></header>
        <div class="preview-stage">
          <div v-if="!backupPreviewUrl&&!backupPoster(backupPreview)" class="preview-placeholder"><RefreshCw class="preview-spinner" :size="32"/><strong>{{ t("Opening preview…") }}</strong></div>
          <img v-else-if="backupPreview&&remoteKind(backupPreview.kind)==='image'" :key="`backup-image:${previewRun}`" :data-preview-run="previewRun" class="preview-image" :src="backupPreviewUrl||backupPoster(backupPreview)" :alt="backupPreview.display_name" @load="previewMediaLoaded"/>
          <video v-else-if="backupPreview&&remoteKind(backupPreview.kind)==='video'" :key="`backup-video:${previewRun}`" :data-preview-run="previewRun" class="preview-video" :src="backupPreviewUrl||undefined" :poster="backupPoster(backupPreview)||undefined" :controls="!videoLoading" autoplay @loadstart="videoLoading=true" @waiting="videoLoading=true" @stalled="videoLoading=true" @playing="videoLoading=false;previewMediaLoaded($event)" @canplay="videoLoading=false" @error="backupPreviewUrl&&mediaUnavailable($event)"></video>
          <div v-else-if="backupPreview&&remoteKind(backupPreview.kind)==='audio'" class="preview-audio"><span><FileAudio :size="54"/></span><h3>{{backupPreview.display_name}}</h3><audio :src="backupPreviewUrl" controls autoplay></audio></div>
          <iframe v-else-if="backupPreview&&remoteKind(backupPreview.kind)==='pdf'" class="preview-pdf" :src="backupPreviewUrl" :title="backupPreview.display_name"></iframe>
          <div v-else class="preview-placeholder"><h3>{{backupPreview?.display_name}}</h3><p>{{ t("This file type does not have a browser preview. You can download it to open it in another app.") }}</p></div>
          <div v-if="videoLoading&&backupPreview&&remoteKind(backupPreview.kind)==='video'&&(backupPreviewUrl||backupPoster(backupPreview))" class="preview-video-loading" role="status" :aria-label="t(&quot;Loading video&quot;)"><RefreshCw class="preview-spinner" :size="32"/></div>
        </div>
      </section>
      <section v-else-if="modal==='upload'" class="modal-card" role="dialog"><div class="modal-header"><div><p class="eyebrow">{{ t("ADD TO {0}", currentFolder?.name?.toUpperCase()??t("HOME")) }}</p><h2>{{ t("Upload files") }}</h2></div><button class="icon-button" :aria-label="t(&quot;Close&quot;)" @click="modal=null"><X :size="19"/></button></div><input ref="fileInput" class="visually-hidden" type="file" multiple @change="onFileInput"/><div class="drop-zone" @dragover.prevent @drop.prevent="onDrop"><Upload :size="25"/><strong>{{ t("Drop files here") }}</strong><p>{{ t("or choose from your device") }}</p><button class="secondary-button" @click="chooseFiles">{{ t("Choose files") }}</button></div><div class="prepared-files"><div v-for="f in pendingFiles" :key="`${f.name}-${f.size}`" class="prepared-file"><span class="prepared-file-icon" :class="fileVisualClass(f.name,fileKind(f.name,f.type),f.type)" :data-file-badge="fileBadge(f.name,fileKind(f.name,f.type),f.type)"><component :is="fileIcon(f.name,fileKind(f.name,f.type),f.type)" :size="25"/></span><div><strong>{{f.name}}</strong><small>{{ t("{0} · Ready", formatSize(f.size)) }}</small></div><Check :size="18"/></div></div><div class="modal-footer"><button class="secondary-button" @click="modal=null">{{ t("Cancel") }}</button><button class="primary-button" :disabled="uploadRunning||!pendingFiles.length" @click="upload">{{ t("Upload {0} file{1}", pendingFiles.length||'', pendingFiles.length===1?'':'s') }}</button></div></section>
      <section v-else-if="modal==='folder'" class="modal-card small-modal" role="dialog"><div class="modal-header"><h2>{{ t("Create a folder") }}</h2><button class="icon-button" :aria-label="t(&quot;Close&quot;)" @click="modal=null"><X :size="19"/></button></div><label class="field-label">{{ t("Folder name") }}<input v-model="folderName" autofocus :placeholder="t(&quot;e.g. Childhood stories&quot;)" @keydown.enter="createFolder"/></label><p class="field-help">{{ t("Created inside {0}.", currentFolder?.name??t("Home")) }}</p><div class="modal-footer"><button class="secondary-button" @click="modal=null">{{ t("Cancel") }}</button><button class="primary-button" :disabled="!folderName.trim()" @click="createFolder">{{ t("Create folder") }}</button></div></section>
      <section v-else-if="modal==='rename'" class="modal-card small-modal" role="dialog"><div class="modal-header"><h2>{{ t("Rename item") }}</h2><button class="icon-button" :aria-label="t(&quot;Close&quot;)" @click="modal=null"><X :size="19"/></button></div><label class="field-label">{{ t("Name") }}<input v-model="editName" autofocus @keydown.enter="rename"/></label><div class="modal-footer"><button class="secondary-button" @click="modal=null">{{ t("Cancel") }}</button><button class="primary-button" @click="rename">{{ t("Rename") }}</button></div></section>
      <section v-else-if="modal==='move'" class="modal-card small-modal" role="dialog"><div class="modal-header"><h2>{{ t("Move {0}", modalItem?.name) }}</h2><button class="icon-button" :aria-label="t(&quot;Close&quot;)" @click="modal=null"><X :size="19"/></button></div><label class="field-label">{{ t("Destination") }}<select v-model="destination" :disabled="folderChoicesLoading"><option value="root">{{ t("Home") }}</option><option v-for="f in moveFolders" :key="f.id" :value="f.id">{{f.name}}</option></select></label><div class="modal-footer"><button class="secondary-button" @click="modal=null">{{ t("Cancel") }}</button><button class="primary-button" :disabled="folderChoicesLoading" @click="move">{{folderChoicesLoading?t("Loading folders…"):t("Move")}}</button></div></section>
      <section v-else-if="modal==='batchMove'" class="modal-card small-modal" role="dialog"><div class="modal-header"><h2>{{ t("Move {0} items", selectedItems.length) }}</h2><button class="icon-button" :aria-label="t(&quot;Close&quot;)" @click="modal=null"><X :size="19"/></button></div><label class="field-label">{{ t("Destination") }}<select v-model="destination" :disabled="folderChoicesLoading"><option value="root">{{ t("Home") }}</option><option v-for="f in batchMoveFolders" :key="f.id" :value="f.id">{{f.name}}</option></select></label><p class="field-help">{{ t("All selected items will move to the same folder.") }}</p><div class="modal-footer"><button class="secondary-button" @click="modal=null">{{ t("Cancel") }}</button><button class="primary-button" :disabled="batchDestinationUnchanged||folderChoicesLoading" @click="moveSelected">{{folderChoicesLoading?t("Loading folders…"):t("Move items")}}</button></div></section>
      <section v-else-if="modal==='share'" class="modal-card share-modal" role="dialog" aria-modal="true">
        <div class="modal-header"><div><p class="eyebrow">{{ t("SECURE LINK") }}</p><h2>{{ t("Share {0}", modalItem?.name) }}</h2></div><button class="icon-button" :aria-label="t(&quot;Close&quot;)" @click="modal=null"><X :size="19"/></button></div>
        <template v-if="!createdShare">
          <p class="share-intro">{{ t("Choose when the link stops working and how many times the item can be downloaded.") }}</p>
          <div class="share-settings">
            <label class="field-label">{{ t("Expiry date") }}<input v-model="shareExpiresAt" type="datetime-local" :min="localDateTime(Date.now()+60000)"/></label>
            <label class="field-label">{{ t("Download limit") }}<input v-model.number="shareMaxDownloads" type="number" min="1" max="10000" inputmode="numeric"/></label>
          </div>
          <button class="share-password-toggle" type="button" :aria-pressed="sharePasswordEnabled" @click="toggleSharePassword"><span class="switch-control" :class="{active:sharePasswordEnabled}"><span></span></span><span><strong>{{ t("Require a password") }}</strong><small>{{ t("Optional · case-sensitive, 4-64 characters") }}</small></span></button>
          <div v-if="sharePasswordEnabled" class="share-password-panel">
            <label class="field-label">{{ t("Password") }}<div class="share-password-control"><input v-model="sharePassword" :aria-label="t(&quot;Share password&quot;)" autocomplete="off" spellcheck="false" :placeholder="t('4-64 characters')"/><button type="button" class="secondary-button" @click="generateSharePassword"><RefreshCw :size="15"/>{{ t("Generate") }}</button></div></label>
          </div>
          <p class="field-help">{{ t("Anyone with the link{0} can open this item until it expires or reaches its limit. Revoke it any time from Sharing.", sharePasswordEnabled?t(t(" and password")):'') }}</p>
          <div class="modal-footer"><button class="secondary-button" @click="modal=null">{{ t("Cancel") }}</button><button class="primary-button" :disabled="shareCreating||!shareSettingsValid" :aria-busy="shareCreating" @click="createShareLink"><RefreshCw v-if="shareCreating" class="preview-spinner" :size="16" aria-hidden="true"/><span aria-live="polite">{{shareCreating?t("Creating share link…"):t("Create share link")}}</span></button></div>
        </template>
        <template v-else>
          <div class="share-created"><span><Check :size="22"/></span><div><strong>{{ t("Share link created") }}</strong><p>{{ t("Expires {0} · {1} downloads", new Date(createdShare.expiresAt).toLocaleString(language), createdShare.maxDownloads) }}</p></div></div>
          <label v-if="createdShare.password" class="field-label share-created-password">{{ t("Password") }}<div class="share-copy-control"><input :value="createdShare.password" readonly/><button type="button" class="secondary-button" @click="copySharePassword"><Copy :size="16"/>{{ t("Copy") }}</button></div></label>
          <p class="field-help">{{ t("Anyone with the link{0} can open this item until either limit is reached.", createdShare.password?t(t(" and password")):'') }}</p>
          <label class="field-label share-link-bottom">{{ t("Share link") }}<div class="share-copy-control"><input :value="shareLink" readonly/><button type="button" class="primary-button" @click="copyLink"><Copy :size="16"/>{{ t("Copy") }}</button></div></label>
        </template>
      </section>
      <section v-else-if="modal==='requestFiles'" class="modal-card share-modal" role="dialog" aria-modal="true">
        <div class="modal-header"><div><p class="eyebrow">{{ t("UPLOAD LINK") }}</p><h2>{{ t("Request files into {0}", modalItem?.name??t("Home")) }}</h2></div><button class="icon-button" :aria-label="t(&quot;Close&quot;)" @click="modal=null"><X :size="19"/></button></div>
        <template v-if="!shareLink">
          <p class="share-intro">{{ t("Anyone with this link and its password can send files into this folder. They cannot browse, open or delete anything.") }}</p>
          <div class="share-settings">
            <label class="field-label">{{ t("Expiry date") }}<input v-model="shareExpiresAt" type="datetime-local" :min="localDateTime(Date.now()+60000)"/></label>
            <label class="field-label">{{ t("Size limit per file (MB)") }}<input v-model.number="requestMaxMb" type="number" min="1" max="2048" inputmode="numeric"/></label>
          </div>
          <label class="field-label">{{ t("File limit") }}<input v-model.number="requestMaxUploads" type="number" min="1" max="1000" inputmode="numeric"/></label>
          <p class="field-help">{{ t("The link stops accepting files once this many have arrived, however many people send them. The size limit applies to each file, up to 2048 MB (2 GB). Files wait under Needs your approval until you keep them.") }}</p>
          <div class="share-password-panel">
            <label class="field-label">{{ t("Password (required)") }}<div class="share-password-control"><input v-model="requestPassword" :aria-label="t(&quot;Upload link password&quot;)" autocomplete="off" spellcheck="false" :placeholder="t('4-64 characters')"/><button type="button" class="secondary-button" @click="generateRequestPassword"><RefreshCw :size="15"/>{{ t("Generate") }}</button></div></label>
          </div>
          <div class="modal-footer"><button class="secondary-button" @click="modal=null">{{ t("Cancel") }}</button><button class="primary-button" :disabled="!requestSettingsValid||requestBusy" @click="createRequestLink">{{requestBusy?t("Creating…"):t("Create upload link")}}</button></div>
        </template>
        <template v-else>
          <div class="share-created"><span><Check :size="22"/></span><div><strong>{{ t("Upload link created") }}</strong><p>{{ t("Up to {0} MB per file · {1} files", requestMaxMb, requestMaxUploads) }}</p></div></div>
          <label class="field-label share-created-password">{{ t("Password") }}<div class="share-copy-control"><input :value="requestPassword" readonly/><button type="button" class="secondary-button" @click="copyRequestPassword"><Copy :size="16"/>{{ t("Copy") }}</button></div></label>
          <p class="field-help">{{ t("Send the password separately from the link.") }}</p>
          <label class="field-label share-link-bottom">{{ t("Upload link") }}<div class="share-copy-control"><input :value="shareLink" readonly/><button type="button" class="primary-button" @click="copyLink"><Copy :size="16"/>{{ t("Copy") }}</button></div></label>
        </template>
      </section>
      <section v-else-if="modal==='update'" class="modal-card update-modal" role="dialog" aria-modal="true" aria-labelledby="update-title">
        <div class="modal-header"><div><p class="eyebrow">{{ t("LIFEDRIVE UPDATE") }}</p><h2 id="update-title">{{ t("Update your app") }}</h2></div><button class="icon-button" :aria-label="t(&quot;Close&quot;)" @click="modal=null"><X :size="19"/></button></div>
        <div class="update-version-row"><span><small>{{ t("Installed") }}</small><strong>v{{currentVersionLabel}}</strong></span><ArrowRight :size="20"/><span class="latest-version"><small>{{ t("Latest") }}</small><strong>v{{updateManifest?.version}}</strong></span></div>
        <div class="update-intro"><ShieldCheck :size="21"/><div><strong>{{ t("Your files stay in LifeDrive") }}</strong><p>{{ t("This updates the app code on your private node. Back up important data before maintaining the node.") }}</p></div></div>
        <ol class="update-steps">
          <li><span>1</span><div><strong>{{ t("Open Terminal") }}</strong><p>{{ t("Use Terminal on the device running LifeDrive, or connect to that device with SSH.") }}</p></div></li>
          <li><span>2</span><div><strong>{{ t("Run the LifeDrive update script") }}</strong><p>{{ t("This uploads and activates the newest official app package.") }}</p><div class="update-command"><code>{{updateManifest?.command}}</code><button type="button" :aria-label="t(&quot;Copy upgrade command&quot;)" @click="copyUpdateCommand"><Copy :size="16"/>{{ t("Copy") }}</button></div></div></li>
          <li><span>3</span><div><strong>{{ t("Return and reload") }}</strong><p>{{ t("Refresh this page after the script finishes. The update button disappears when the locally published app reports v{0}.", updateManifest?.version) }}</p></div></li>
        </ol>
        <p class="update-help">{{ t("The browser cannot safely install private-node software by itself, so this version requires one terminal command.") }}</p>
        <div class="modal-footer"><button class="primary-button" @click="modal=null">{{ t("Done") }}</button></div>
      </section>
      <section v-else-if="modal==='help'" class="modal-card guide-modal" role="dialog"><div class="modal-header"><div><p class="eyebrow">{{ t("BEGINNER'S GUIDE") }}</p><h2>{{ t("Using Inoku") }}</h2></div><button class="icon-button" :aria-label="t(&quot;Close&quot;)" @click="modal=null"><X :size="19"/></button></div><div class="guide-status"><ShieldCheck :size="22"/><div><strong>{{connectionState==='connected'?t("Your uploads are stored on LifeDrive"):t("Your files remain available locally")}}</strong><p>{{ t("Completed uploads are committed to the LifeDrive File MiMei, and this browser keeps a local cache for fast previews.") }}</p></div></div><div class="help-content guide-steps"><p><strong>{{ t("Open content") }}</strong><span>{{ t("Click a folder to enter it. Click a file to preview it.") }}</span></p><p><strong>{{ t("See details") }}</strong><span>{{ t("Double-click an item or choose Details from its three-dot menu.") }}</span></p><p><strong>{{ t("Add and organize") }}</strong><span>{{ t("Choose Add to upload files or create a folder. Use Select for batch actions.") }}</span></p><p><strong>{{ t("Find anything") }}</strong><span>{{ t("Use Search or press ⌘K / Ctrl+K.") }}</span></p></div><div class="modal-footer"><button class="secondary-button" @click="modal='info'">{{ t("Protection details") }}</button><button class="primary-button" @click="modal=null">{{ t("Start using Inoku") }}</button></div></section>
      <section v-else-if="modal==='profile'" class="modal-card profile-editor-modal" role="dialog" aria-modal="true" aria-labelledby="profile-title">
        <div class="modal-header profile-modal-header"><div><p class="eyebrow">{{ t("YOUR PROFILE") }}</p><h2 id="profile-title">{{ t("Profile and account") }}</h2></div><button class="icon-button" :aria-label="t(&quot;Close&quot;)" @click="modal=null"><X :size="19"/></button></div>
        <form class="profile-editor-form" @submit.prevent="saveProfile">
          <div class="profile-modal-scroll">
            <div class="profile-avatar-editor">
              <button class="profile-avatar-picker" type="button" :aria-label="t(&quot;Choose profile picture&quot;)" @click="chooseProfileAvatar">
                <img v-if="profileAvatarDataUrl" :src="profileAvatarDataUrl" :alt="t(&quot;Profile picture preview&quot;)"/>
                <span v-else>{{profileDraftInitials}}</span>
                <i><Camera :size="17"/></i>
              </button>
              <input ref="profileFileInput" class="visually-hidden" type="file" accept="image/jpeg,image/png,image/webp,image/gif,image/avif" @change="onProfileAvatar"/>
              <label class="field-label profile-display-name">{{ t("Display name") }}<input v-model="profileDisplayName" name="profile-display-name" autocomplete="nickname" autocapitalize="words" maxlength="80" :placeholder="t(&quot;Name shown in LifeDrive&quot;)"/></label>
            </div>
            <p v-if="profileAvatarError" class="profile-avatar-error" role="alert">{{profileAvatarError}}</p>
            <div class="profile-fields">
              <label class="field-label">{{ t("Profile content") }}<textarea v-model="profileBio" maxlength="500" rows="4" :placeholder="t(&quot;A short introduction, family note, or anything you want to remember.&quot;)"></textarea><small>{{profileBio.length}} / 500</small></label>
            </div>
            <p v-if="profileSaveError" class="profile-save-error" role="alert">{{profileSaveError}}</p>
          </div>
          <div class="modal-footer profile-modal-footer"><button v-if="!demoMode" type="button" class="danger-quiet" @click="signOutOwner">{{ t("Sign out") }}</button><span></span><button type="button" class="secondary-button" @click="modal=null">{{ t("Cancel") }}</button><button type="submit" class="primary-button" :disabled="profileSaving||profileSavePending||!profileDisplayName.trim()"><RefreshCw v-if="profileSaving" class="preview-spinner" :size="16"/>{{profileSavePending?t("Saving in background"):profileSaving?t("Saving…"):t("Save profile")}}</button></div>
        </form>
      </section>
      <section v-else class="modal-card" role="dialog"><div class="modal-header"><div><p class="eyebrow">{{ t("LIFEDRIVE STATUS") }}</p><h2>{{ t("Technical details") }}</h2></div><button class="icon-button" :aria-label="t(&quot;Close&quot;)" @click="modal=null"><X :size="19"/></button></div><div class="technical-grid"><div><small>{{ t("App version") }}</small><strong>{{currentVersionLabel?`v${currentVersionLabel}`:t("Unavailable")}}</strong></div><div><small>{{ t("Leither app ID") }}</small><strong>{{LIFEDRIVE_APP_ID}}</strong></div><div><small>{{ t("Bound node") }}</small><strong>{{nodeId||t("Not bound")}}</strong></div><div><small>{{ t("Node address") }}</small><strong>{{nodeUrl()||t("Not resolved")}}</strong></div><div><small>{{ t("Server storage") }}</small><strong>{{ t("Private local File MiMei") }}</strong></div><div><small>{{ t("Public address") }}</small><strong>{{ownerSession?.publicUsername?`@${ownerSession.publicUsername}`:'—'}}</strong></div><div><small>{{ t("Device key") }}</small><strong>{{ownerSession?`${ownerSession.deviceLabel} · ${ownerSession.uid}`:'—'}}</strong></div><div><small>{{ t("User profile MiMei") }}</small><strong>{{activeProfile?.mid||'—'}}</strong></div><div><small>{{ t("Drive MiMei") }}</small><strong>{{ownerMid||'—'}}</strong></div></div><div class="modal-footer"><button class="primary-button" @click="modal=null">{{ t("Done") }}</button></div></section>
    </div>
    <Transition name="toast"><div v-if="toast" class="toast-message"><Check :size="20"/>{{toast}}</div></Transition>
    <nav class="mobile-bottom-nav"><button v-for="n in nav" :key="n.id" :class="{active:activeView===n.id}" @click="n.id==='files'?goHome():go(n.id)"><component :is="n.icon" :size="19"/><span>{{n.label}}</span></button></nav>
  </div>
</template>
