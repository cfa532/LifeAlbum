<script setup lang="ts">
import { computed, markRaw, nextTick, onBeforeUnmount, onMounted, ref, watch } from "vue";
import {
  ArchiveRestore, ArrowLeft, ArrowRight, ArrowUpFromLine, Camera, Check, ChevronDown, ChevronRight, CircleHelp,
  Clock3, Copy, Download, Ellipsis, File as FileIcon, FileArchive, FileAudio, FileCode2, FileImage,
  FileSpreadsheet, FileText, FileType2, FileVideo, Files, Folder, FolderOpen, Grid2X2, Info, LayoutList, Link2, LockKeyhole,
  Menu, MoreHorizontal, Move, Pause, Play, Plus, RefreshCw, Search, Settings,
  Presentation, ShieldCheck, SlidersHorizontal, Trash2, Upload, Wifi, X,
} from "lucide-vue-next";
import { deleteFileBlob, getFileBlob, LIFEDRIVE_APP_ID, loadDriveState, putFileBlob, saveDriveState } from "./driveStorage";
import { installDeviceIdentity, installPastedDeviceIdentity, loadDeviceIdentity, removeDeviceIdentity, type DeviceIdentityMetadata } from "./deviceIdentity";
import { forgetHousehold, isNodeId, linkedNodeId, needsPlainHTTP, nodeUrl, useNode } from "./leitherRuntime";
import { copyOnLeither, createShareOnLeither, uploadOverLink, openShare as resolveShareToken, shareContentUrl, createFolderOnLeither, getLeitherHealth, getOwnerProfile, getOwnerSession, getStorageSettings, driveFileUrl, LEITHER_NODE_URL, listLeitherObjects, listLeitherTrash, loginOwner, logoutOwner, moveOnLeither, purgeOnLeither, readFromLeither, restoreOnLeither, setOwnerProfile, setStorageMax, trashOnLeither, type RemoteObject, type StorageSettings, uploadProfileAvatar, uploadToLeither, validateOwnerSession, claimQRLoginPassport, createQRLoginRequest, loginOwnerWithPassport, randomId, type QRLoginRequest, listPendingDeliveries, acceptPendingDelivery, rejectPendingDelivery, type PendingDelivery } from "./leitherClient";
import type { OwnerSession } from "./ownerAuth";
import QRCode from "qrcode";
import FilePagination from "./FilePagination.vue";

type View = "files" | "search" | "transfers" | "trash" | "settings";
type Kind = "folder" | "image" | "audio" | "video" | "pdf" | "file";
type Modal = "folder" | "upload" | "rename" | "move" | "batchMove" | "share" | "requestFiles" | "shareAccess" | "update" | "help" | "profile" | "info" | "preview" | null;
type Item = { id:string; name:string; kind:Kind; parentId:string|null; sizeBytes:number; size:string; modified:string; modifiedAt:number; detail:string; accent:string; protected:boolean; trashedAt?:number|null; originalParentId?:string|null; blobId?:string; mimeType?:string; remoteId?:string; trashPath?:string; demo?:boolean };
type Transfer = { id:string; name:string; detail:string; progress:number; status:"active"|"paused"|"failed"|"complete"; kind:Kind };
type ShareRecord = { token:string; itemId:string; createdAt:number; expiresAt:number; maxDownloads:number; downloads:number; password?:string };
type UserProfile = { mid:string; displayName:string; bio:string; avatarDataUrl:string; updatedAt:number };
type State = { version:number; items:Item[]; transfers:Transfer[]; shares?:ShareRecord[]; profiles?:Record<string,UserProfile> };
type UploadCandidate = { file:File; parentPath:string; parentId:string|null };
type DroppedFile = { file:File; relativePath:string };
type UpdateManifest = { product:string; version:string; releasedAt:string; command:string };

const stamp = Date.now();
const demoMode=import.meta.env.VITE_INOKU_DEMO==="true";
const seedItems:Item[] = [
  {id:"family",name:"Family photos",kind:"folder",parentId:null,sizeBytes:0,size:"1 item",modified:"Today",modifiedAt:stamp-1e3,detail:"Photographs gathered from family devices.",accent:"folder-family",protected:true,demo:true},
  {id:"letters",name:"Letters & documents",kind:"folder",parentId:null,sizeBytes:0,size:"Empty folder",modified:"Yesterday",modifiedAt:stamp-864e5,detail:"Scanned letters and certificates.",accent:"folder-letters",protected:true,demo:true},
  {id:"hangzhou",name:"1998 — Summer in Hangzhou.jpg",kind:"image",parentId:null,sizeBytes:4800000,size:"4.8 MB",modified:"Today",modifiedAt:stamp-2e3,detail:"Scanned from a family album.",accent:"memory-lake",protected:true,demo:true},
  {id:"voice",name:"Dad's voice — Sunday lunch.m4a",kind:"audio",parentId:null,sizeBytes:18200000,size:"18.2 MB",modified:"Aug 18",modifiedAt:stamp-3456e5,detail:"12 min 48 sec · Recorded on iPhone",accent:"memory-audio",protected:true,demo:true},
  {id:"videos",name:"Home videos",kind:"folder",parentId:null,sizeBytes:0,size:"Empty folder",modified:"Aug 16",modifiedAt:stamp-5184e5,detail:"Birthdays, holidays, and ordinary days.",accent:"folder-videos",protected:true,demo:true},
  {id:"travel",name:"Travel documents.pdf",kind:"pdf",parentId:null,sizeBytes:2100000,size:"2.1 MB",modified:"Aug 12",modifiedAt:stamp-864e6,detail:"Saved locally · Protection pending",accent:"memory-document",protected:false,demo:true},
  {id:"picnic",name:"Family picnic — West Lake.jpg",kind:"image",parentId:"family",sizeBytes:3200000,size:"3.2 MB",modified:"Aug 20",modifiedAt:stamp-1728e5,detail:"Inside Family photos",accent:"memory-garden",protected:true,demo:true},
];
const seedTransfers:Transfer[] = [];
const saved = loadDriveState<State>();
const legacyDemoItems=new Set(["recipe","notes"]),legacyDemoTransfers=new Set(["t1","t2","t3","t4"]);
const initialItems=(saved?.items??seedItems).filter(item=>!legacyDemoItems.has(item.id));
const initialTransfers=(saved?.transfers??seedTransfers).filter(transfer=>!legacyDemoTransfers.has(transfer.id)).map(transfer=>transfer.status==="active"||transfer.status==="paused"?{...transfer,status:"failed" as const,detail:"Interrupted before completion"}:transfer);
const items=ref(initialItems), transfers=ref(initialTransfers), shares=ref(saved?.shares??[]), profiles=ref(saved?.profiles??{});
const connectionState=ref<"connecting"|"connected"|"offline">("connecting"), remoteObjects=ref<Record<string,RemoteObject>>({});
const restoredOwnerSession=getOwnerSession()??(demoMode?{appId:"demo-app",createdAt:Date.now(),sid:"demo-session",uid:"demo-owner",deviceLabel:"Demo browser",publicUsername:"local-owner",authMode:"leither-key" as const}:null);
const ownerSession=ref<OwnerSession|null>(restoredOwnerSession),authState=ref<"checking"|"required"|"authenticated">(demoMode?"authenticated":ownerSession.value?"checking":"required");
const ownerDevice=ref<DeviceIdentityMetadata|null>(null),authBusy=ref(false),authError=ref("");
// Signing in by scanning a code with the phone. qrNodeId is asked for only when
// the page cannot already tell which node it is talking to: served by the
// household's own node it can, and on the shared client it cannot, because
// nothing has named a household yet. See docs/LIFEDRIVE_QR_LOGIN.md.
// Files an anonymous sender delivered over an upload link, which nobody has
// agreed to yet. See pending_entries.go.
const pendingDeliveries=ref<PendingDelivery[]>([]),pendingBusy=ref("");
const qrOpen=ref(false),qrNodeId=ref(""),qrCanvas=ref<HTMLCanvasElement|null>(null),qrExpiresIn=ref(0),qrLocating=ref(false);
let qrRequest:QRLoginRequest|null=null,qrPollTimer:number|undefined,qrCountdownTimer:number|undefined;
const ownerMid=ref("");
const storageSettings=ref<StorageSettings|null>(null),storageLimitGb=ref(""),storageBusy=ref(false),storageSaving=ref(false),storageError=ref(""),storageRestartRequired=ref(false);
const profile=ref<UserProfile|null>(demoMode&&ownerSession.value?profiles.value[ownerSession.value.uid]??null:null),profileSaving=ref(false),profileSavePending=ref(false),profileSaveError=ref("");

const activeView=ref<View>("files"), folderId=ref<string|null>(null), viewMode=ref<"grid"|"list">("grid"), sortBy=ref("Recently modified");
const requestedFilePage=ref(1), filePageSize=ref(50), filesHeading=ref<HTMLElement|null>(null);
const folderLoading=ref(false), folderLoadError=ref(""), searchLoading=ref(false), folderChoicesLoading=ref(false);
let folderListingRun=0, searchListingRun=0, folderChoicesRun=0, trashListingRun=0;
const query=ref(""), kindFilter=ref<"all"|Kind>("all"), protectionFilter=ref("all"), filtersOpen=ref(false), selected=ref<Item|null>(null);
const menuId=ref<string|null>(null), transferMenuId=ref<string|null>(null), addMenu=ref(false), modal=ref<Modal>(null), modalItemId=ref<string|null>(null);
const selectionMode=ref(false), selectedIds=ref<Set<string>>(new Set());
const folderName=ref(""), editName=ref(""), destination=ref("root"), pendingFiles=ref<File[]>([]), uploadRunning=ref(false), shareLink=ref(""), toast=ref(""), mobileMenu=ref(false);
const shareExpiresAt=ref(""), shareMaxDownloads=ref(10), sharePasswordEnabled=ref(false), sharePassword=ref(""), shareCreatedToken=ref("");
const shareAccessError=ref(""), shareAccessBlocked=ref(false), activeShareToken=ref("");
const sharePasswordPrompt=ref(false), sharePasswordEntry=ref(""), sharePasswordBusy=ref(false);
const requestMaxMb=ref(100), requestMaxUploads=ref(5), requestPassword=ref(""), requestBusy=ref(false);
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
type LinkUpload={file:File;name:string;size:number;status:"ready"|"sending"|"failed";progress:number;detail:string};
const linkUploads=ref<LinkUpload[]>([]), linkUploadBusy=ref(false);
// A share link is a visitor surface, not a way into the drive. This flag selects
// the share-only view, so the owner's app shell is never rendered behind it.
const shareVisit=ref(isShareRequest());
const identityPasteOpen=ref(false), identityPaste=ref("");
const sharedVisitor=ref<{name:string;kind:string;url:string;expiresAt:string;viewersUsed:number;maxViewers:number;maxBytes:number}|null>(null);
const installedServerVersion=ref(""), installedManifest=ref<UpdateManifest|null>(null), updateManifest=ref<UpdateManifest|null>(null);
const profileDisplayName=ref(""), profileBio=ref(""), profileAvatarDataUrl=ref(""), profileAvatarFile=ref<File|null>(null), profileAvatarError=ref("");
const driveDropActive=ref(false);let driveDragDepth=0;
const fileInput=ref<HTMLInputElement|null>(null), linkUploadInput=ref<HTMLInputElement|null>(null), identityFileInput=ref<HTMLInputElement|null>(null), profileFileInput=ref<HTMLInputElement|null>(null), searchInput=ref<HTMLInputElement|null>(null), thumbnailUrls=ref<Record<string,string>>({}), previewUrl=ref(""), previewText=ref<string|null>(null), previewLoading=ref(false); let toastTimer:number|undefined, itemClickTimer:number|undefined, thumbnailRun=0;

const nav=computed(()=>[
  {id:"files" as View,label:"Files",icon:Files},{id:"search" as View,label:"Search",icon:Search},
  {id:"transfers" as View,label:"Transfers",icon:ArrowUpFromLine,badge:(transfers.value.filter(t=>t.status==="active").length+pendingDeliveries.value.length)||undefined},
  {id:"trash" as View,label:"Trash",icon:Trash2},{id:"settings" as View,label:"Settings",icon:Settings},
]);
const currentFolder=computed(()=>folderId.value?items.value.find(i=>i.id===folderId.value)??null:null);
const crumbs=computed(()=>{const out:Item[]=[];let cur=currentFolder.value;while(cur){out.unshift(cur);cur=cur.parentId?items.value.find(i=>i.id===cur?.parentId)??null:null}return out});
function sorted(values:Item[]){return [...values].sort((a,b)=>sortBy.value==="Name"?a.name.localeCompare(b.name):sortBy.value==="Size"?b.sizeBytes-a.sizeBytes:sortBy.value==="Type"?a.kind.localeCompare(b.kind)||a.name.localeCompare(b.name):b.modifiedAt-a.modifiedAt)}
const folderItems=computed(()=>sorted(items.value.filter(i=>!i.trashedAt&&i.parentId===folderId.value)));
// Keep the full folder for counts and batch actions; only render the current page.
const filePageCount=computed(()=>Math.max(1,Math.ceil(folderItems.value.length/filePageSize.value)));
const filePage=computed(()=>Math.min(requestedFilePage.value,filePageCount.value));
const pagedFolderItems=computed(()=>folderItems.value.slice((filePage.value-1)*filePageSize.value,filePage.value*filePageSize.value));
const pageSelected=computed(()=>pagedFolderItems.value.length>0&&pagedFolderItems.value.every(item=>selectedIds.value.has(item.id)));
const selectedItems=computed(()=>folderItems.value.filter(item=>selectedIds.value.has(item.id)));
const searchItems=computed(()=>{const q=query.value.trim().toLowerCase();return sorted(items.value.filter(i=>!i.trashedAt&&(kindFilter.value==="all"||i.kind===kindFilter.value)&&(protectionFilter.value==="all"||(protectionFilter.value==="protected")===i.protected)&&(!q||i.name.toLowerCase().includes(q)||i.detail.toLowerCase().includes(q))))});
const trashItems=computed(()=>sorted(items.value.filter(i=>i.trashedAt&&!items.value.find(p=>p.id===i.parentId)?.trashedAt)));
const thumbnailItems=computed(()=>activeView.value==="files"?pagedFolderItems.value:activeView.value==="search"?searchItems.value:[]);
const modalItem=computed(()=>items.value.find(i=>i.id===modalItemId.value)??null);
const previewItems=computed(()=>items.value.filter(item=>!item.trashedAt&&item.kind!=="folder"&&item.parentId===(modalItem.value?.parentId??null)));
const usedBytes=computed(()=>items.value.filter(i=>!i.trashedAt&&i.kind!=="folder").reduce((n,i)=>n+i.sizeBytes,0));
const serverUsedBytes=computed(()=>storageSettings.value?.usage_available?Number(storageSettings.value.used_bytes)||0:usedBytes.value);
const storageUsagePercent=computed(()=>storageSettings.value?.storage_max_bytes?Math.min(100,(serverUsedBytes.value/storageSettings.value.storage_max_bytes)*100):0);
const activeTransfers=computed(()=>transfers.value.filter(t=>t.status==="active"||t.status==="paused")), failedTransfers=computed(()=>transfers.value.filter(t=>t.status==="failed")), completeTransfers=computed(()=>transfers.value.filter(t=>t.status==="complete"));
// The node this browser is bound to. Not LEITHER_NODE_URL: that is the origin
// the page was served from, which for the shared client is the machine hosting
// it rather than anybody's drive. useNode resolves the real one at pairing.
const nodeId=ref("");
const connectionLabel=computed(()=>connectionState.value==="connected"?"LifeDrive connected":connectionState.value==="connecting"?"Connecting…":"Local cache");
const storageStatusLabel=computed(()=>connectionState.value==="connected"?"Stored on LifeDrive":"Saved locally");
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
const ownerDisplayName=computed(()=>activeProfile.value?.displayName.trim()||ownerSession.value?.publicUsername||ownerSession.value?.deviceLabel||"LifeDrive owner");
const ownerAvatarDataUrl=computed(()=>activeProfile.value?.avatarDataUrl||"");
const ownerInitials=computed(()=>ownerDisplayName.value.trim().split(/\s+/).map(part=>part[0]).join("").slice(0,2).toUpperCase()||"LO");
const profileDraftInitials=computed(()=>profileDisplayName.value.trim().split(/\s+/).map(part=>part[0]).join("").slice(0,2).toUpperCase()||ownerInitials.value);

saveDriveState({version:4,items:items.value,transfers:transfers.value,shares:shares.value,profiles:demoMode?profiles.value:{}});
watch([items,transfers,shares,profiles],()=>saveDriveState({version:4,items:items.value,transfers:transfers.value,shares:shares.value,profiles:demoMode?profiles.value:{}}),{deep:true});
watch([folderId,sortBy,filePageSize],()=>{requestedFilePage.value=1},{flush:"sync"});
watch(filePageCount,count=>{requestedFilePage.value=Math.min(requestedFilePage.value,count)});
watch(filePage,()=>{closeFloatingMenus();selected.value=null;if(itemClickTimer){clearTimeout(itemClickTimer);itemClickTimer=undefined}});
watch(()=>thumbnailItems.value.map(item=>`${item.id}:${item.kind}:${item.modifiedAt}:${itemSource(item)}`).join("|"),refreshThumbnails,{immediate:true});
watch(modal,(next,previous)=>{if(previous==="preview"&&next!=="preview")releasePreviewUrl()});
watch(folderId,()=>clearSelection());
watch([activeView,folderId],([view],[previousView])=>{
  if(view==="search"&&view!==previousView)void loadSearchListing();
  if(view==="trash"&&view!==previousView)void loadTrashListing();
  if(view==="files")void syncFromLeither();
});
watch(modal,value=>{if(value==="move"||value==="batchMove")void loadFolderChoices()});
function closeFloatingMenus(){menuId.value=null;transferMenuId.value=null;addMenu.value=false}
function clearSelection(){selectionMode.value=false;selectedIds.value=new Set()}
function go(view:View){activeView.value=view;selected.value=null;if(view!=="files")clearSelection();closeFloatingMenus();mobileMenu.value=false;if(view==="settings")void loadStorageSettings()}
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
function fileBadge(name:string,kind:Kind,mimeType=""){const visual=fileVisual(name,kind,mimeType);return visual==="pdf"?"PDF":visual==="word"?"DOC":visual==="sheet"?"XLS":visual==="presentation"?"PPT":visual==="archive"?"ZIP":visual==="text"?"TXT":visual==="code"?"</>":""}
function fileVisualClass(name:string,kind:Kind,mimeType=""){return`file-visual-${fileVisual(name,kind,mimeType)}`}
function accent(kind:Kind){return kind==="folder"?"folder-new":kind==="image"?"memory-garden":kind==="audio"?"memory-audio":"memory-document"}
function formatSize(n:number){if(!n)return"0 B";const u=["B","KB","MB","GB","TB","PB"],x=Math.min(Math.floor(Math.log(n)/Math.log(1024)),u.length-1),v=n/1024**x;return`${v>=10||!x?v.toFixed(0):v.toFixed(1)} ${u[x]}`}
function fileKind(f:File):Kind{
  const extension=f.name.toLowerCase().split(".").pop()??"";
  if(f.type.startsWith("image/")||["jpg","jpeg","png","gif","webp","svg","bmp","avif","heic","heif"].includes(extension))return"image";
  if(f.type.startsWith("audio/")||["mp3","m4a","aac","wav","ogg","flac","opus"].includes(extension))return"audio";
  if(f.type.startsWith("video/")||["mp4","mov","m4v","webm","avi","mkv"].includes(extension))return"video";
  if(f.type==="application/pdf"||extension==="pdf")return"pdf";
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
    if(typeof release.version==="string"&&release.version)updateManifest.value={product:"LifeDriveServerApp",version:release.version,releasedAt:"",command:"npx --yes @inoku/lifedrive@latest --upgrade"};
  }catch{/* The update notice stays hidden if npm cannot be checked. */}
}
async function copyUpdateCommand(){
  const command=updateManifest.value?.command;
  if(!command)return;
  try{await navigator.clipboard.writeText(command);notify("Upgrade command copied to clipboard.")}catch{notify("Select and copy the command manually.")}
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
function releasePreviewUrl(){if(previewUrl.value){releaseObjectUrl(previewUrl.value);previewUrl.value=""}previewText.value=null}
function isTextFile(item:Item){return Boolean(item.mimeType?.toLowerCase().startsWith("text/")||/\.(txt|md|markdown|json|csv|log|xml|yaml|yml)$/i.test(item.name))}
async function refreshThumbnails(){
  const run=++thumbnailRun;
  const visible=thumbnailItems.value.filter(item=>["image","video"].includes(item.kind)&&!item.trashedAt).map(item=>({id:item.id,kind:item.kind,source:itemSource(item)}));
  // Release the previous page's covers and show images before video covers finish.
  for(const url of Object.values(thumbnailUrls.value))releaseObjectUrl(url);
  thumbnailUrls.value=Object.fromEntries(visible.filter(item=>item.kind==="image"&&item.source).map(item=>[item.id,item.source]));
  for(const item of visible){
    if(run!==thumbnailRun)return;
    if(item.kind!=="video"||!item.source)continue;
    // Address the file rather than downloading it. A thumbnail used to cost a
    // full transfer of every image and every video in the drive, because the
    // cover was drawn from a Blob -- opening the drive pulled entire videos
    // across the network to draw one frame. An <img> fetches what it needs, and
    // a <video> asking for metadata fetches a few range requests instead of the
    // whole file.
    const cover=await createVideoCover(item.source);
    // A page change invalidates this run, including a cover still being generated.
    if(run!==thumbnailRun){if(cover)releaseObjectUrl(cover);return}
    if(cover)thumbnailUrls.value[item.id]=cover;
  }
}
function releaseObjectUrl(url:string){if(url.startsWith("blob:"))URL.revokeObjectURL(url)}
// The drive URL for an item, or an object URL when the bytes are only local --
// a file still uploading, or one opened from a share.
function itemSource(item:Item):string{
  if(item.remoteId&&!item.trashedAt){try{return driveFileUrl(remoteObjects.value[item.remoteId]?.path??"")}catch{/* drive not open yet */}}
  return "";
}
function createVideoCover(sourceUrl:string):Promise<string|null>{
  return new Promise(resolve=>{
    const video=document.createElement("video"),canvas=document.createElement("canvas");
    let finished=false;
    const timeout=window.setTimeout(()=>finish(null),10000);
    function finish(result:string|null){if(finished){if(result)URL.revokeObjectURL(result);return}finished=true;clearTimeout(timeout);video.removeAttribute("src");video.load();resolve(result)}
    function capture(){
      if(!video.videoWidth||!video.videoHeight)return finish(null);
      const scale=Math.min(1,640/video.videoWidth);canvas.width=Math.max(1,Math.round(video.videoWidth*scale));canvas.height=Math.max(1,Math.round(video.videoHeight*scale));
      const context=canvas.getContext("2d");if(!context)return finish(null);context.drawImage(video,0,0,canvas.width,canvas.height);
      canvas.toBlob(cover=>finish(cover?URL.createObjectURL(cover):null),"image/jpeg",0.82);
    }
    video.preload="metadata";video.muted=true;video.playsInline=true;video.crossOrigin="anonymous";
    video.addEventListener("loadeddata",capture,{once:true});video.addEventListener("error",()=>finish(null),{once:true});video.src=sourceUrl;video.load();
  });
}
async function openPreview(item:Item){
  if(item.kind==="folder")return openFolder(item);
  selected.value=null;menuId.value=null;modalItemId.value=item.id;releasePreviewUrl();previewLoading.value=true;modal.value="preview";
  // Media streams from the drive: the browser range-fetches as it plays and can
  // seek, instead of waiting for a whole file to arrive before the first frame.
  // Text still needs the bytes in hand, and anything with no drive URL -- a
  // local file mid-upload, or a share -- falls back to fetching them.
  const source=["video","audio"].includes(item.kind)?itemSource(item):"";
  if(source)previewUrl.value=source;
  else{const blob=await ensureItemBlob(item);if(blob){if(isTextFile(item))previewText.value=await blob.text();else previewUrl.value=URL.createObjectURL(blob)}}
  previewLoading.value=false;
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
function remoteDate(value:string|null){const time=value?Date.parse(value):NaN;return Number.isFinite(time)?time:Date.now()}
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
  return {id:remote.object_id,name:remote.display_name,kind,parentId:parent?.id??(remote.parent_id==="root"||remote.parent_id==="/"?null:remote.parent_id),sizeBytes:Number(remote.plaintext_size)||0,size:kind==="folder"?"Folder":formatSize(Number(remote.plaintext_size)||0),modified:trashed?"Deleted from LifeDrive":new Date(modifiedAt).toLocaleDateString(undefined,{month:"short",day:"numeric"}),modifiedAt,detail:"Stored on LifeDrive · Direct Leither File path",accent:accent(kind),protected:true,mimeType:remote.media_type,remoteId:remote.original_path||remote.object_id,trashPath:remote.trash_path,trashedAt:trashed?modifiedAt:null};
}
async function ensureItemBlob(item:Item):Promise<Blob|null>{
  if(item.blobId){const cached=await getFileBlob(item.blobId);if(cached)return cached}
  if(isShareRequest())return null;
  const remote=item.remoteId?remoteObjects.value[item.remoteId]:undefined;if(!remote)return null;
  try{const blob=await readFromLeither(remote),blobId=`remote_${remote.object_id}`;await putFileBlob(blobId,blob);item.blobId=blobId;return blob}catch{return null}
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
    if(local)Object.assign(local,mapped,{id:local.id,blobId:local.blobId,trashedAt:null,originalParentId:undefined,trashPath:undefined});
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
  folderLoading.value=true;folderLoadError.value="";connectionState.value="connecting";
  try{
    const listing=await listLeitherObjects(path);
    if(run!==folderListingRun||folderId.value!==parentId||folderPath(currentFolder.value)!==path||authState.value!=="authenticated")return;
    // Also filter responses from older nodes that ignore the shallow-list flag.
    const direct=listing.objects.filter(object=>remoteParentPath(object.path)===path);
    mergeRemoteListing(direct,path,false,false,!listing.truncated,snapshot);
    connectionState.value="connected";
    if(listing.truncated)notify("This folder listing is incomplete because the node’s listing limit was reached.",6500);
  }catch{
    if(run!==folderListingRun||folderId.value!==parentId||folderPath(currentFolder.value)!==path||authState.value!=="authenticated")return;
    connectionState.value="offline";
    folderLoadError.value="Could not refresh this folder. Showing any saved items.";
    notify(folderLoadError.value);
    if(!getOwnerSession()){ownerSession.value=null;authState.value="required"}
  }finally{if(run===folderListingRun)folderLoading.value=false}
}
async function loadSearchListing(){
  if(demoMode||authState.value!=="authenticated")return;
  const run=++searchListingRun,snapshot=listingSnapshot();searchLoading.value=true;
  try{
    const listing=await listLeitherObjects("/",{recursive:true});
    if(run!==searchListingRun||activeView.value!=="search"||authState.value!=="authenticated")return;
    mergeRemoteListing(listing.objects,"/",true,false,!listing.truncated,snapshot);
    if(listing.truncated)notify("Search is limited to the items returned by the node.",6500);
  }catch{if(run===searchListingRun)notify("Could not load the whole drive for search. Showing saved results.")}
  finally{if(run===searchListingRun)searchLoading.value=false}
}
async function loadFolderChoices(){
  if(demoMode||authState.value!=="authenticated")return;
  const run=++folderChoicesRun,snapshot=listingSnapshot();folderChoicesLoading.value=true;
  try{
    const listing=await listLeitherObjects("/",{recursive:true,foldersOnly:true});
    if(run!==folderChoicesRun||authState.value!=="authenticated")return;
    mergeRemoteListing(listing.objects.filter(object=>object.kind==="folder"),"/",true,true,!listing.truncated,snapshot);
    if(listing.truncated)notify("Some destination folders could not be listed.",6500);
  }catch{notify("Could not load destination folders. Showing saved folders.")}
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
      if(local){local.trashedAt=local.trashedAt||Date.now();local.trashPath=object.trash_path;local.modified="Deleted from LifeDrive";local.protected=true}
      else items.value.push(remoteItem(object,true));
    }
  }catch{notify("Could not refresh Trash. Showing any saved items.")}
}
async function loadNodeHealth(){
  try{const health=await getLeitherHealth();installedServerVersion.value=health.server_version??"";nodeId.value=health.node_id??""}catch{/* Folder listing reports connection failures. */}
}

async function bootstrapOwner(){
  if(demoMode){ownerMid.value="demo-lifeDrive-file-mimei";authState.value="authenticated";connectionState.value="offline";await loadOwnerProfile();return}
  // Point at this owner's node before anything calls it. The identity names the
  // household, and its node is that name's registered address.
  // An identity stored before node-id routing carries no node, and nothing in
  // the browser can supply one: the node id is written by the household's own
  // node when it issues the identity. Ask for the file again rather than failing
  // later with a message about a node the owner never removed.
  try{
    ownerDevice.value=await loadDeviceIdentity(LIFEDRIVE_APP_ID);
    if(ownerDevice.value&&!ownerDevice.value.nodeId){ownerDevice.value=null;authState.value="required";authError.value="This browser was paired before LifeDrive addressed nodes by id. Pair it again with the identity file from your node.";return}
    // The identity names the node when there is one; otherwise the link does.
    const named=ownerDevice.value?.nodeId||linkedNodeId();
    if(named)await useNode(named)
  }catch{ownerDevice.value=null;authError.value="This browser could not open its protected device identity."}
  const restored=getOwnerSession();
  if(!restored){if(ownerDevice.value){await submitOwnerLogin()}else authState.value="required";return}
  try{const access=await validateOwnerSession();ownerMid.value=access.drive_mid??"";ownerSession.value=restored;authState.value="authenticated";await Promise.all([loadOwnerProfile(),syncFromLeither(),loadNodeHealth(),loadPendingDeliveries()])}
  catch{ownerMid.value="";ownerSession.value=null;if(ownerDevice.value){await submitOwnerLogin()}else{authState.value="required";authError.value="Your session ended. Pair this browser again."}}
}
async function submitOwnerLogin(){
  if(authBusy.value||!ownerDevice.value)return;
  authBusy.value=true;authState.value="checking";authError.value="";
  try{const session=await loginOwner();const access=await validateOwnerSession();ownerMid.value=access.drive_mid??"";ownerSession.value=session;authState.value="authenticated";await Promise.all([loadOwnerProfile(),syncFromLeither(),loadNodeHealth(),loadPendingDeliveries()])}
  catch(error){await logoutOwner();ownerMid.value="";ownerSession.value=null;authState.value="required";const code=error instanceof Error?error.message:"";authError.value=code.includes("bootstrap.unavailable")?"This identity file does not name a node. Create a new one on your LifeDrive node and pair with that.":code.includes("ed25519_unavailable")?"This page is served over plain HTTP, where browsers do not offer the key store an identity file needs. Sign in by scanning with your phone instead.":code.includes("permission")||code.includes("not_owner")?"This device key is not authorized for this LifeDrive.":"LifeDrive could not verify this device with Leither."}
  finally{authBusy.value=false}
}
function chooseIdentityFile(){identityFileInput.value?.click()}
function toggleIdentityPaste(){identityPasteOpen.value=!identityPasteOpen.value;authError.value=""}
function identityError(error:unknown,pasted:boolean){
  const code=error instanceof Error?error.message:"";
  return code.includes("ed25519_unavailable")?"This page is served over plain HTTP, where browsers do not offer the key store an identity file needs. Sign in by scanning with your phone instead.":
    code.includes("wrong_lifedrive_identity")?"That identity belongs to a different LifeDrive.":
    pasted?"That text is not a valid LifeDrive device identity. Copy the whole block, including both braces.":
    "That file is not a valid LifeDrive device identity.";
}
async function onIdentityFile(event:Event){
  const input=event.target as HTMLInputElement,file=input.files?.[0];input.value="";if(!file||authBusy.value)return;
  await pairWithIdentity(()=>installDeviceIdentity(file,LIFEDRIVE_APP_ID),false);
}
// Setup prints the identity next to the file path for exactly this: the owner is
// usually reading it in a terminal on the machine they are pairing, so pasting
// is the shortest path and needs no file transfer.
async function submitPastedIdentity(){
  if(!identityPaste.value.trim()||authBusy.value)return;
  await pairWithIdentity(()=>installPastedDeviceIdentity(identityPaste.value,LIFEDRIVE_APP_ID),true);
}
async function pairWithIdentity(install:()=>Promise<DeviceIdentityMetadata>,pasted:boolean){
  authBusy.value=true;authState.value="checking";authError.value="";
  try{ownerDevice.value=await install();await useNode(ownerDevice.value.nodeId??"")}
  catch(error){authState.value="required";authError.value=identityError(error,pasted);authBusy.value=false;return}
  identityPaste.value="";identityPasteOpen.value=false;
  authBusy.value=false;await submitOwnerLogin()
}
// Signing in by scanning a code with the phone.
//
// The browser holds no key in this flow: it mints an ephemeral keypair, draws
// the public half in the code, and the phone -- which does hold the identity --
// mints a short pass, seals it to that key and leaves it on the node. Polling is
// how the browser learns it arrived, because the phone cannot reach it.
// See docs/LIFEDRIVE_QR_LOGIN.md.
const QR_LOGIN_TTL_MS=2*60*1000,QR_LOGIN_POLL_MS=1500;
// Said plainly and early. A secure page can reach no node, so every attempt
// below would fail the same way with a different sentence.
const plainHTTPNotice=needsPlainHTTP
  ?`Open this page over http:// instead. A secure page cannot reach your node directly, and LifeDrive no longer relays anybody's files through a gateway. Try http://${typeof window==="undefined"?"":window.location.host}${typeof window==="undefined"?"":window.location.pathname}`
  :"";
function stopQRLogin(){window.clearTimeout(qrPollTimer);window.clearInterval(qrCountdownTimer);qrPollTimer=undefined;qrCountdownTimer=undefined;qrRequest=null}
function closeQRLogin(){stopQRLogin();qrOpen.value=false;qrExpiresIn.value=0;authError.value=""}
function openQRLogin(){authError.value="";qrOpen.value=true;qrNodeId.value=linkedNodeId();if(nodeUrl()||qrNodeId.value)void startQRLogin()}
// The node id is asked for only when the page cannot already tell which node it
// is talking to. Served by the household's own node it can, and the field never
// appears; on the shared client nothing has named a household yet, and the page
// origin is the client rather than anybody's drive.
async function startQRLogin(){
  authError.value="";
  const id=qrNodeId.value.trim();
  if(id){
    if(!isNodeId(id)){authError.value="That is not a LifeDrive node id.";return}
    // Finding the node is a lookup and a health check or two, so it is not
    // instant on a cold browser; saying so beats a button that looks stuck.
    // Not through authError: that is the box for something having gone wrong,
    // and this is the opposite -- work in progress, with a turning spinner to
    // say the page has not simply stopped.
    qrLocating.value=true;
    try{await useNode(id)}finally{qrLocating.value=false}
  }
  const endpoint=nodeUrl();
  if(!endpoint){authError.value=plainHTTPNotice||(id?"Your node did not answer at any address it advertises.":"Enter the node id LifeDrive setup printed, so this browser knows which LifeDrive to open.");return}
  stopQRLogin();
  const request=createQRLoginRequest(id,endpoint);
  qrRequest=request;qrExpiresIn.value=Math.round(QR_LOGIN_TTL_MS/1000);
  await nextTick();
  try{if(qrCanvas.value)await QRCode.toCanvas(qrCanvas.value,request.payload,{width:232,margin:1})}
  catch{stopQRLogin();authError.value="This browser could not draw the sign-in code.";return}
  // The code stops being useful the moment the node drops the record, so the
  // countdown is the node's window rather than a display flourish.
  qrCountdownTimer=window.setInterval(()=>{
    qrExpiresIn.value-=1;
    if(qrExpiresIn.value<=0){stopQRLogin();authError.value="That code expired. Show a new one and scan it with your phone."}
  },1000);
  pollQRLogin(request);
}
function pollQRLogin(request:QRLoginRequest){
  qrPollTimer=window.setTimeout(async()=>{
    if(qrRequest!==request)return;
    try{
      const passport=await claimQRLoginPassport(request);
      if(qrRequest!==request)return;
      stopQRLogin();await completeQRLogin(passport);
    }catch(error){
      if(qrRequest!==request)return;
      const code=error instanceof Error?error.message:"";
      // "Nothing there yet" is the normal answer until somebody scans, so it
      // keeps the poll going rather than ending it.
      if(code.includes("qr_login.pending")){pollQRLogin(request);return}
      stopQRLogin();
      // "Unknown entry" is the node answering, not failing to answer: it is
      // running a LifeDrive older than this page. Reporting that as an
      // unreachable node sends the reader to look at their network for a
      // version problem, which is exactly what it did once.
      authError.value=code.includes("qr_login.expired")?"That code expired. Show a new one and scan it with your phone.":
        code.includes("qr_login.invalid_payload")?"That sign-in was not meant for this browser. Show a new code and scan it again.":
        code.includes("unknown LifeDrive entry")?"This node is running an older LifeDrive that cannot sign a browser in by scanning. Update the node, or open LifeDrive from one that is up to date.":
        "LifeDrive could not reach your node to finish the phone sign-in.";
    }
  },QR_LOGIN_POLL_MS);
}
async function completeQRLogin(passport:Awaited<ReturnType<typeof claimQRLoginPassport>>){
  authBusy.value=true;authState.value="checking";authError.value="";
  try{
    const session=await loginOwnerWithPassport(passport);
    const access=await validateOwnerSession();
    ownerMid.value=access.drive_mid??"";ownerSession.value=session;qrOpen.value=false;authState.value="authenticated";
    await Promise.all([loadOwnerProfile(),syncFromLeither(),loadNodeHealth(),loadPendingDeliveries()]);
  }catch(error){
    await logoutOwner();ownerMid.value="";ownerSession.value=null;authState.value="required";
    const code=error instanceof Error?error.message:"";
    authError.value=code.includes("permission")||code.includes("not_owner")?"That phone is not authorized for this LifeDrive.":
      "LifeDrive could not verify the pass your phone sent.";
  }finally{authBusy.value=false}
}
async function forgetThisDevice(){
  if(!demoMode){await logoutOwner();await removeDeviceIdentity(LIFEDRIVE_APP_ID)}
  ownerDevice.value=null;ownerMid.value="";ownerSession.value=null;profile.value=null;authState.value="required";modal.value=null;authError.value="This browser is no longer paired. Your recovery identity file can pair it again.";
}
async function loadStorageSettings(){
  if(authState.value!=="authenticated"||storageBusy.value)return;
  storageBusy.value=true;storageError.value="";
  try{const settings=await getStorageSettings();storageSettings.value=settings;storageLimitGb.value=String(settings.storage_max_gb||Math.max(1,Math.round(settings.storage_max_bytes/1e9)));storageRestartRequired.value=settings.usage_available?settings.restart_required:storageRestartRequired.value||settings.restart_required}
  catch{storageError.value="The storage limit is unavailable. Check that Leither can read its datastore configuration."}
  finally{storageBusy.value=false}
}
async function saveStorageLimit(){
  const value=storageLimitGb.value.trim(),numeric=Number(value);
  if(storageBusy.value||!/^\d+$/.test(value)||!Number.isSafeInteger(numeric)||numeric<=0){storageError.value="Enter a whole number of gigabytes greater than zero.";return}
  storageBusy.value=true;storageSaving.value=true;storageError.value="";
  try{const settings=await setStorageMax(value);storageSettings.value=settings;storageLimitGb.value=String(settings.storage_max_gb);storageRestartRequired.value=true;notify("Storage limit saved. Restart the Leither service or the server to apply it.",6500)}
  catch(error){const code=error instanceof Error?error.message:"";storageError.value=code.includes("limit_below_usage")?"Choose a limit larger than the data already stored on this Leither node.":"The storage limit could not be saved on the Leither node."}
  finally{storageSaving.value=false;storageBusy.value=false}
}
function openProfile(){
  const current=activeProfile.value;
  profileDisplayName.value=current?.displayName||ownerSession.value?.publicUsername||"";
  profileBio.value=current?.bio||"";
  profileAvatarDataUrl.value=current?.avatarDataUrl||"";
  profileAvatarFile.value=null;
  profileAvatarError.value="";profileSaveError.value="";
  modal.value="profile";
}
function avatarUrl(cid?:string){return cid?`${LEITHER_NODE_URL}/ipfs/${cid}`:""}

// A shared link carries only an opaque token: the drive MID and the item path
// stay out of the URL. share_open resolves it after checking expiry and the
// distinct-browser count, then returns the locator the page reads over /mm/.
function formatShareExpiry(value:string){const parsed=Date.parse(value);return Number.isFinite(parsed)?new Date(parsed).toLocaleString():value}
function shareLinkFor(token:string){
  const node=nodeId.value||ownerDevice.value?.nodeId||linkedNodeId();
  if(!demoMode&&isNodeId(node))return `https://inoku.uk/share/${encodeURIComponent(token)}?n=${encodeURIComponent(node)}`;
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
  if(demoMode){profile.value=profiles.value[session.uid]??{mid:"demo-user-profile-mimei",displayName:"Local Owner",bio:"Keeping family memories close.",avatarDataUrl:"",updatedAt:Date.now()};return}
  try{
    const result=await getOwnerProfile(),savedProfile=result.profile;
    profile.value={mid:result.profile_mid,displayName:result.exists?savedProfile.display_name:session.publicUsername,bio:result.exists?savedProfile.bio:"",avatarDataUrl:result.exists?avatarUrl(savedProfile.avatar_cid):"",updatedAt:result.exists?Date.parse(savedProfile.updated_at)||Date.now():0};
  }catch{profile.value={mid:"",displayName:session.publicUsername,bio:"",avatarDataUrl:"",updatedAt:0}}
}
function chooseProfileAvatar(){profileFileInput.value?.click()}
function readAvatarFile(file:File){return new Promise<string>((resolve,reject)=>{const reader=new FileReader();reader.onload=()=>typeof reader.result==="string"?resolve(reader.result):reject(new Error("invalid image"));reader.onerror=()=>reject(reader.error??new Error("image read failed"));reader.readAsDataURL(file)})}
async function onProfileAvatar(event:Event){
  const input=event.target as HTMLInputElement,file=input.files?.[0];input.value="";if(!file)return;
  profileAvatarError.value="";
  if(!["image/jpeg","image/png","image/webp","image/gif","image/avif"].includes(file.type)){profileAvatarError.value="Choose a JPG, PNG, WebP, GIF, or AVIF image.";return}
  if(file.size>1_500_000){profileAvatarError.value="Choose an image smaller than 1.5 MB.";return}
  try{profileAvatarDataUrl.value=await readAvatarFile(file);profileAvatarFile.value=file}catch{profileAvatarError.value="That image could not be opened."}
}
async function saveProfile(){
  const session=ownerSession.value,displayName=profileDisplayName.value.trim();if(profileSaving.value||profileSavePending.value||!session||!displayName)return;
  profileSaving.value=true;profileSaveError.value="";
  const previousProfile=profile.value,avatarFile=profileAvatarFile.value;
  const next={mid:profile.value?.mid??"",displayName,bio:profileBio.value.trim(),avatarDataUrl:profileAvatarDataUrl.value,updatedAt:Date.now()};
  if(demoMode){profiles.value={...profiles.value,[session.uid]:next};profile.value=next;profileSaving.value=false;modal.value=null;notify("Demo profile saved in this browser.");return}
  profile.value=next;profileSaving.value=false;profileSavePending.value=true;modal.value=null;notify("Saving your profile in the background…",60000);
  try{
      const savedProfile=await (avatarFile
        ?uploadProfileAvatar(avatarFile,{displayName:next.displayName,bio:next.bio})
        :setOwnerProfile({displayName:next.displayName,bio:next.bio,avatarAction:profileAvatarDataUrl.value?"keep":"remove"}));
      profile.value={...next,displayName:savedProfile.display_name,bio:savedProfile.bio,avatarDataUrl:avatarUrl(savedProfile.avatar_cid),updatedAt:Date.parse(savedProfile.updated_at)||Date.now()};
      profileAvatarFile.value=null;notify("Profile saved privately on your LifeDrive node.");
  }catch{profile.value=previousProfile;profileSaveError.value="Your profile could not be saved on the LifeDrive node.";notify("Your profile could not be saved. Open your profile and try again.",6500)}
  finally{profileSaving.value=false;profileSavePending.value=false}
}
async function signOutOwner(){if(!demoMode)await logoutOwner();forgetHousehold();ownerMid.value="";ownerSession.value=null;profile.value=null;storageSettings.value=null;storageLimitGb.value="";storageRestartRequired.value=false;authState.value="required";modal.value=null;selected.value=null;clearSelection();authError.value=""}
async function runUploads(candidates:UploadCandidate[]){
  if(uploadRunning.value||!candidates.length)return false;
  uploadRunning.value=true;
  const jobs=candidates.map(candidate=>{const kind=fileKind(candidate.file);return{...candidate,kind,transfer:{id:`t_${randomId()}`,name:candidate.file.name,detail:`${formatSize(candidate.file.size)} · Waiting to upload`,progress:1,status:"active",kind} as Transfer}});
  transfers.value.unshift(...jobs.map(job=>job.transfer));
  notify(`${jobs.length} file${jobs.length===1?" is":"s are"} uploading in the background. Keep this page open until finished, especially for large files.`,6500);
  let completed=0,failed=0;
  try{
    for(const {file,parentPath,parentId,kind,transfer} of jobs){
      const blobId=`blob_${randomId()}`,objectId=`file_${randomId()}`;
      let local:Item|null=null;
      updateTransfer(transfer.id,{detail:`${formatSize(file.size)} · Preparing upload`});
      try{
        await putFileBlob(blobId,file);
        const ts=Date.now();
        local={id:objectId,name:file.name,kind,parentId,sizeBytes:file.size,size:formatSize(file.size),modified:"Just now",modifiedAt:ts,detail:"Saved locally · Sending to LifeDrive",accent:accent(kind),protected:false,blobId,mimeType:file.type};items.value.unshift(local);
        updateTransfer(transfer.id,{detail:`${formatSize(file.size)} · Sending to LifeDrive`});
        const remote=await uploadToLeither(file,{parentPath,kind},progress=>updateTransfer(transfer.id,{progress,detail:`${formatSize(file.size)} · ${progress>=95?"Finalizing on your server":"Sending to LifeDrive"}`}));
        remoteObjects.value[remote.object_id]=remote;Object.assign(local,{detail:"Stored on LifeDrive · Direct Leither File path",protected:true,remoteId:remote.object_id});connectionState.value="connected";
        updateTransfer(transfer.id,{status:"complete",progress:100,detail:`${formatSize(file.size)} · Stored on LifeDrive`});completed++;
      }catch(error){const code=error instanceof Error?error.message:"lifedrive.remote.unavailable";if(local)local.detail="Saved locally · LifeDrive upload failed";updateTransfer(transfer.id,{status:"failed",detail:`${local?"Saved locally · ":""}Upload failed · ${code}`});connectionState.value="offline";failed++}
    }
  }finally{void refreshThumbnails();uploadRunning.value=false}
  if(!failed)notify(`${completed} file${completed===1?"":"s"} uploaded to LifeDrive.`);
  else if(completed)notify(`${completed} uploaded; ${failed} need${failed===1?"s":""} attention in Transfers.`,5200);
  else notify(`${failed} upload${failed===1?"":"s"} failed. Open Transfers for details.`,5200);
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
  if(uploadRunning.value){notify("An upload is already running. Drop these items again when it finishes.",5200);return}
  const basePath=folderPath(currentFolder.value),baseParentId=folderId.value;
  try{
    const dropped=await collectDroppedFiles(dataTransfer);
    if(!dropped.files.length&&!dropped.directories.length){notify("No readable files or folders were dropped.");return}
    const directories=[...new Set(dropped.directories)].sort((a,b)=>a.split("/").length-b.split("/").length||a.localeCompare(b));
    if(directories.length){
      notify(`Preparing ${directories.length} folder${directories.length===1?"":"s"} on LifeDrive…`,5200);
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
    if(!dropped.files.length){notify(`${directories.length} folder${directories.length===1?"":"s"} added to LifeDrive.`);return}
    const candidates=dropped.files.map(({file,relativePath})=>{
      const parentPath=joinRemotePath(basePath,relativeParent(relativePath));
      const parentId=parentPath===basePath?baseParentId:items.value.find(item=>item.kind==="folder"&&!item.trashedAt&&(item.remoteId===parentPath||itemPath(item)===parentPath))?.id??baseParentId;
      return{file,parentPath,parentId};
    });
    await runUploads(candidates);
    if(directories.length)await syncFromLeither();
  }catch{notify("The dropped items could not be prepared for upload.",5200)}
}
function warnBeforeUnload(event:BeforeUnloadEvent){if(!uploadRunning.value)return;event.preventDefault();event.returnValue=""}
async function createFolder(){
  const name=folderName.value.trim();if(!name)return;
  const local:Item={id:`fld_${randomId()}`,name,kind:"folder",parentId:folderId.value,sizeBytes:0,size:"Empty folder",modified:"Just now",modifiedAt:Date.now(),detail:"Saved locally · Sending to LifeDrive",accent:"folder-new",protected:false};
  items.value.unshift(local);folderName.value="";modal.value=null;
  try{const {object:remote,changed}=await createFolderOnLeither(name,folderPath(currentFolder.value));remoteObjects.value[remote.object_id]=remote;Object.assign(local,{detail:"Stored on LifeDrive · Direct Leither File path",protected:true,remoteId:remote.object_id});connectionState.value="connected";notify(changed?`${name} created on LifeDrive.`:`${name} was already in your LifeDrive.`)}
  catch(error){const code=error instanceof Error?error.message:"lifedrive.remote.unavailable";local.detail="Saved locally · LifeDrive folder creation failed";connectionState.value="offline";notify(`${name} was saved locally. LifeDrive refused it: ${code}`)}
}
async function download(item:Item){
  if(item.kind==="folder")return openFolder(item);
  const share=activeShareToken.value&&location.hash===`#share=${activeShareToken.value}`?shares.value.find(candidate=>candidate.token===activeShareToken.value&&candidate.itemId===item.id):undefined;
  if(share&&share.expiresAt<=Date.now())return notify("This share link has expired.");
  if(share&&share.downloads>=share.maxDownloads)return notify("This share link has reached its download limit.");
  let blob=await ensureItemBlob(item);if(!blob&&item.demo)blob=new Blob([`Inoku demo item\nName: ${item.name}\n${item.detail}\n`],{type:"text/plain"});if(!blob)return notify("The file could not be read from LifeDrive.");
  const url=URL.createObjectURL(blob),a=document.createElement("a");a.href=url;a.download=item.name;a.style.display="none";document.body.appendChild(a);a.click();a.remove();setTimeout(()=>URL.revokeObjectURL(url),1000);
  if(share)share.downloads+=1;
  notify(share?`${item.name} downloaded · ${share.maxDownloads-share.downloads} remaining.`:`${item.name} downloaded.`)
}
function openRename(item:Item){modalItemId.value=item.id;editName.value=item.name;menuId.value=null;modal.value="rename"}
async function rename(){
  const item=modalItem.value,name=editName.value.trim();if(!item||!name)return;const wasRemote=Boolean(item.remoteId);
  if(items.value.some(candidate=>candidate.id!==item.id&&candidate.parentId===item.parentId&&!candidate.trashedAt&&candidate.name===name))return notify("An item with that name already exists here.");
  try{if(item.remoteId){const parent=item.parentId?items.value.find(candidate=>candidate.id===item.parentId)??null:null,result=await moveOnLeither(item.remoteId,folderPath(parent),name);replaceRemotePrefix(result.source_path,result.destination_path)}item.name=name;item.modified="Just now";item.modifiedAt=Date.now();modal.value=null;notify(wasRemote?"Item renamed on LifeDrive.":"Item renamed locally.")}
  catch{notify("Rename could not be completed on LifeDrive.")}
}
function descendants(id:string){const out=new Set([id]);let changed=true;while(changed){changed=false;for(const i of items.value)if(i.parentId&&out.has(i.parentId)&&!out.has(i.id)){out.add(i.id);changed=true}}return out}
const moveFolders=computed(()=>{const excluded=modalItem.value?descendants(modalItem.value.id):new Set<string>();return items.value.filter(i=>i.kind==="folder"&&!i.trashedAt&&!excluded.has(i.id))});
const batchMoveFolders=computed(()=>{const excluded=new Set<string>();for(const item of selectedItems.value)for(const id of descendants(item.id))excluded.add(id);return items.value.filter(item=>item.kind==="folder"&&!item.trashedAt&&!excluded.has(item.id))});
const batchDestinationUnchanged=computed(()=>(destination.value==="root"?null:destination.value)===folderId.value);
function openMove(item:Item){modalItemId.value=item.id;destination.value=item.parentId??"root";menuId.value=null;modal.value="move"}
async function move(){
  const item=modalItem.value;if(!item)return;const wasRemote=Boolean(item.remoteId),parentId=destination.value==="root"?null:destination.value,parent=parentId?items.value.find(candidate=>candidate.id===parentId)??null:null;
  if(items.value.some(candidate=>candidate.id!==item.id&&candidate.parentId===parentId&&!candidate.trashedAt&&candidate.name===item.name))return notify("An item with that name already exists there.");
  try{if(item.remoteId){const result=await moveOnLeither(item.remoteId,folderPath(parent),item.name);replaceRemotePrefix(result.source_path,result.destination_path)}item.parentId=parentId;item.modified="Just now";item.modifiedAt=Date.now();modal.value=null;selected.value=null;notify(wasRemote?"Item moved on LifeDrive.":"Item moved locally.")}
  catch{notify("Move could not be completed on LifeDrive.")}
}
function copiedName(item:Item){if(item.kind==="folder")return`${item.name} copy`;const index=item.name.lastIndexOf(".");return index>0?`${item.name.slice(0,index)} copy${item.name.slice(index)}`:`${item.name} copy`}
function cloneTree(sourceId:string,parentId:string|null,rootName:string,sourcePrefix?:string,destinationPrefix?:string,isRoot=true):Item[]{
  const source=items.value.find(i=>i.id===sourceId);if(!source)return[];const children=items.value.filter(i=>i.parentId===sourceId&&!i.trashedAt),id=`copy_${randomId()}`,remoteId=source.remoteId&&sourcePrefix&&destinationPrefix&&source.remoteId.startsWith(sourcePrefix)?destinationPrefix+source.remoteId.slice(sourcePrefix.length):undefined;
  const copy:Item={...source,id,name:isRoot?rootName:source.name,parentId,modified:"Just now",modifiedAt:Date.now(),protected:Boolean(remoteId),trashedAt:null,originalParentId:undefined,trashPath:undefined,remoteId};items.value.push(copy);const made=[copy];for(const child of children)made.push(...cloneTree(child.id,id,rootName,sourcePrefix,destinationPrefix,false));return made;
}
async function copyOne(item:Item){
  const name=copiedName(item),parent=item.parentId?items.value.find(candidate=>candidate.id===item.parentId)??null:null;if(items.value.some(candidate=>candidate.parentId===item.parentId&&!candidate.trashedAt&&candidate.name===name))return false;
  if(item.remoteId){const result=await copyOnLeither(item.remoteId,folderPath(parent),name);cloneTree(item.id,item.parentId,name,result.source_path,result.destination_path)}else cloneTree(item.id,item.parentId,name);return true;
}
async function copyItem(item:Item){menuId.value=null;const wasRemote=Boolean(item.remoteId);try{const copied=await copyOne(item);notify(copied?`${item.name} copied${wasRemote?" on LifeDrive":" locally"}.`:"A copy with that name already exists.")}catch{notify("Copy could not be completed on LifeDrive.")}}
async function copySelected(){const chosen=[...selectedItems.value];let completed=0;for(const item of chosen){try{if(await copyOne(item))completed++}catch{}}clearSelection();notify(`${completed} of ${chosen.length} item${chosen.length===1?"":"s"} copied.`)}
function openBatchMove(){if(!selectedItems.value.length)return;destination.value=folderId.value??"root";modal.value="batchMove"}
async function moveSelected(){
  const chosen=[...selectedItems.value];if(!chosen.length)return;const parentId=destination.value==="root"?null:destination.value,parent=parentId?items.value.find(candidate=>candidate.id===parentId)??null:null,now=Date.now();let completed=0;
  for(const item of chosen){try{if(item.remoteId){const result=await moveOnLeither(item.remoteId,folderPath(parent),item.name);replaceRemotePrefix(result.source_path,result.destination_path)}item.parentId=parentId;item.modified="Just now";item.modifiedAt=now;completed++}catch{}}
  modal.value=null;clearSelection();notify(`${completed} of ${chosen.length} item${chosen.length===1?"":"s"} moved.`)
}
function markTrashed(item:Item,trashPath?:string){const ids=descendants(item.id),ts=Date.now();for(const candidate of items.value)if(ids.has(candidate.id)){candidate.trashedAt=ts;candidate.originalParentId=candidate.parentId;candidate.modified="Deleted just now";candidate.modifiedAt=ts}item.trashPath=trashPath}
async function trashOne(item:Item){let trashPath:string|undefined;if(item.remoteId){const result=await trashOnLeither(item.remoteId);trashPath=result.trash_path}markTrashed(item,trashPath)}
async function trashItem(item:Item){const wasRemote=Boolean(item.remoteId);try{await trashOne(item);selected.value=null;menuId.value=null;notify(`${item.name} moved to Trash${wasRemote?" on LifeDrive":" locally"}.`)}catch{notify("The item could not be moved to Trash on LifeDrive.")}}
async function trashSelected(){const chosen=[...selectedItems.value];if(!chosen.length)return;let completed=0;for(const item of chosen){try{await trashOne(item);completed++}catch{}}clearSelection();notify(`${completed} of ${chosen.length} item${chosen.length===1?"":"s"} moved to Trash.`)}
async function restore(item:Item){
  const wasRemote=Boolean(item.remoteId&&item.trashPath),originalParentPath=item.remoteId?.slice(0,item.remoteId.lastIndexOf("/"))||"/",parent=items.value.find(i=>!i.trashedAt&&i.kind==="folder"&&(i.id===item.originalParentId||i.remoteId===originalParentPath))??null;
  try{if(item.remoteId&&item.trashPath){const result=await restoreOnLeither(item.trashPath,parent?folderPath(parent):originalParentPath,item.name);replaceRemotePrefix(item.remoteId,result.destination_path)}for(const candidate of items.value)if(descendants(item.id).has(candidate.id))candidate.trashedAt=null;item.parentId=parent?.id??(originalParentPath==="/"?null:originalParentPath);item.trashPath=undefined;item.modified="Restored just now";item.modifiedAt=Date.now();notify(`${item.name} restored${wasRemote?" on LifeDrive":" locally"}.`)}
  catch{notify("The item could not be restored on LifeDrive.")}
}
async function purge(ids:Set<string>){const gone=items.value.filter(i=>ids.has(i.id)),remaining=items.value.filter(i=>!ids.has(i.id));items.value=remaining;const used=new Set(remaining.map(i=>i.blobId).filter(Boolean));for(const id of new Set(gone.map(i=>i.blobId).filter(Boolean) as string[]))if(!used.has(id))await deleteFileBlob(id)}
async function deleteForever(item:Item){if(!confirm(`Permanently delete “${item.name}”? This cannot be undone.`))return;try{if(item.trashPath)await purgeOnLeither(item.trashPath);await purge(descendants(item.id));notify(`${item.name} permanently removed from LifeDrive.`)}catch{notify("Permanent deletion failed; the item remains in Trash.")}}
async function emptyTrash(){if(!trashItems.value.length||!confirm("Permanently remove every item in Trash?"))return;const roots=[...trashItems.value],total=roots.length;let completed=0;for(const item of roots){try{if(item.trashPath)await purgeOnLeither(item.trashPath);await purge(descendants(item.id));completed++}catch{}}notify(completed===total?"Trash emptied.":`${completed} of ${total} Trash items permanently removed.`)}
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
  requestBusy.value=true;
  try{
    const created=await createShareOnLeither(folder?itemPath(folder):"/","upload",new Date(expiresAt).toISOString(),
      requestMaxUploads.value,requestPassword.value,Math.round(Number(requestMaxMb.value)*1024*1024));
    shareCreatedToken.value=created.share.token;shareLink.value=shareLinkFor(created.share.token);
  }catch(error){
    // toastMessage never existed, so this failure used to throw inside its own
    // handler and the owner saw nothing at all.
    const code=error instanceof Error?error.message:"";
    notify(code.includes("invalid_path")?"That folder is not on your LifeDrive yet, so it cannot receive files.":
      code.includes("invalid_size_limit")?"Choose a size limit between 1 MB and 2048 MB.":
      code.includes("password")?"An upload link needs a password of 4-64 characters.":
      "LifeDrive could not create that upload link.");
  }
  finally{requestBusy.value=false}
}
async function createShareLink(){
  const item=modalItem.value,expiresAt=Date.parse(shareExpiresAt.value);if(!item||!shareSettingsValid.value||!Number.isFinite(expiresAt))return;
  try{
    const password=sharePasswordEnabled.value?sharePassword.value:"";
    const created=await createShareOnLeither(itemPath(item),item.kind==="folder"?"folder":"file",new Date(expiresAt).toISOString(),shareMaxDownloads.value,password);
    const token=created.share.token;
    const record:ShareRecord={token,itemId:item.id,createdAt:Date.now(),expiresAt,maxDownloads:shareMaxDownloads.value,downloads:0,password:password||undefined};
    shares.value.push(record);shareCreatedToken.value=token;shareLink.value=shareLinkFor(token);
  }catch(error){
    const code=error instanceof Error?error.message:"";
    notify(code.includes("invalid_path")?"That item is not on your LifeDrive yet, so it cannot be shared.":
      "LifeDrive could not create that share link.");
  }
}
async function copyLink(){try{await navigator.clipboard.writeText(shareLink.value);modal.value=null;notify("Link copied to clipboard.")}catch{notify("Copy the selected link manually.")}}
async function copyRequestPassword(){try{await navigator.clipboard.writeText(requestPassword.value);notify("Upload password copied.")}catch{notify("Copy the password manually.")}}
async function copySharePassword(){const password=createdShare.value?.password??"";try{await navigator.clipboard.writeText(password);notify("Share password copied.")}catch{notify("Copy the password manually.")}}
function retry(){go("files");openUpload();notify("Choose the file again to restart its upload.")}
function removeTransfer(t:Transfer){transfers.value=transfers.value.filter(item=>item.id!==t.id);transferMenuId.value=null}
function clearCompleted(){if(!completeTransfers.value.length||!confirm("Clear completed transfers from this activity list?"))return;transfers.value=transfers.value.filter(t=>t.status!=="complete");notify("Completed transfers cleared.")}
function setKindFilter(kind:"all"|Kind){kindFilter.value=kind;if(kind==="all")protectionFilter.value="all"}
function resetFilters(){kindFilter.value="all";protectionFilter.value="all";sortBy.value="Recently modified"}
function itemLocation(item:Item){return items.value.find(parent=>parent.id===item.parentId)?.name??"Home"}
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
  try{
    const resolved=await resolveShareToken(activeShareToken.value,password);
    sharedVisitor.value={
      name:resolved.name,kind:resolved.share.kind,
      url:shareContentUrl(resolved.share_mid,resolved.name),
      expiresAt:resolved.share.expires_at,maxBytes:Number(resolved.share.max_bytes)||0,
      viewersUsed:resolved.share.viewers_used,maxViewers:resolved.share.max_viewers,
    };
    sharePasswordPrompt.value=false;shareAccessError.value="";linkUploadPassword.value=password;
  }catch(error){
    const code=error instanceof Error?error.message:"";
    if(code.includes("password_required")||code.includes("password_invalid")){
      sharePasswordPrompt.value=true;
      shareAccessError.value=code.includes("password_invalid")?"That password is incorrect. Passwords are case-sensitive.":"";
      return;
    }
    shareAccessBlocked.value=true;
    shareAccessError.value=code.includes("expired")?"This share link has expired.":
      code.includes("exhausted")?"This share link has reached its viewer limit.":
      code.includes("not_found")?"This share link is no longer available.":
      "LifeDrive could not open this share link.";
  }finally{sharePasswordBusy.value=false}
}
// Choosing and sending are two steps, as in the owner's upload modal: the files
// are listed first so the sender can see what they picked before it leaves.
function chooseLinkUploads(event:Event){
  const input=event.target as HTMLInputElement;
  if(linkUploadBusy.value)return;
  for(const file of [...(input.files??[])]){
    linkUploads.value.push({file:markRaw(file),name:file.name,size:file.size,status:"ready",progress:0,detail:"Ready to send"});
  }
  input.value="";
}
function removeLinkUpload(index:number){
  if(!linkUploadBusy.value)linkUploads.value.splice(index,1);
}
async function sendLinkUploads(){
  if(linkUploadBusy.value)return;
  // Pressing the button again is a retry, so failed rows become sendable first.
  for(const row of linkUploads.value)if(row.status==="failed"){row.status="ready";row.progress=0;row.detail="Ready to send"}
  if(!linkUploads.value.some(row=>row.status==="ready"))return;
  linkUploadBusy.value=true;
  const sent:string[]=[];
  // Each pass takes the next ready row. A row either leaves the list on success
  // or becomes "failed", so this always terminates.
  for(;;){
    const row=linkUploads.value.find(entry=>entry.status==="ready");
    if(!row)break;
    row.status="sending";row.detail="Sending";row.progress=0;
    try{
      const stored=await uploadOverLink(row.file,activeShareToken.value,linkUploadPassword.value,progress=>{row.progress=progress});
      sent.push(stored.display_name);
      // A delivered file leaves the list: the toast reports it, and what remains
      // on screen is only what still needs the sender's attention.
      linkUploads.value.splice(linkUploads.value.indexOf(row),1);
      if(sharedVisitor.value)sharedVisitor.value.viewersUsed=stored.uploads_used;
    }catch(error){
      const code=error instanceof Error?error.message:"";
      row.status="failed";
      row.detail=code.includes("already_sent")?"You have already sent a file with this name":
        code.includes("too_large")?`Too large for this link (max ${formatSize(sharedVisitor.value?.maxBytes??0)})`:
        code.includes("exhausted")?"This link has reached its file limit":
        code.includes("expired")?"This link has expired":
        code.includes("password")?"This link no longer accepts this password":
        "LifeDrive could not accept this file";
    }
  }
  linkUploadBusy.value=false;
  if(sent.length){
    // The file is held for the owner now, not filed. Saying "sent" and nothing
    // else would leave the sender expecting it to be there already.
    notify(sent.length===1?`Sent as ${sent[0]}. It is waiting for the owner to accept it.`:`${sent.length} files sent. They are waiting for the owner to accept them.`,6000);
  }
}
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
    const chosen=prompt("That upload link is gone. Which folder should this file go to?","/");
    if(!chosen)return;
    destination=chosen;
  }
  pendingBusy.value=delivery.pending_path;
  try{
    const accepted=await acceptPendingDelivery(delivery.pending_path,delivery.destination?"":destination);
    notify(`Saved to ${accepted.destination_path}`);
    await Promise.all([loadPendingDeliveries(),syncFromLeither()]);
  }catch(error){
    const code=error instanceof Error?error.message:"";
    notify(code.includes("destination_unknown")?"That upload link is gone. Choose a folder for this file.":"LifeDrive could not save that file.");
  }finally{pendingBusy.value=""}
}
async function rejectDelivery(delivery:PendingDelivery){
  if(pendingBusy.value||!confirm(`Discard ${delivery.display_name}? It is deleted rather than moved to the trash.`))return;
  pendingBusy.value=delivery.pending_path;
  try{await rejectPendingDelivery(delivery.pending_path);notify("Discarded.");await loadPendingDeliveries()}
  catch{notify("LifeDrive could not discard that file.")}
  finally{pendingBusy.value=""}
}
function submitSharePassword(){if(sharePasswordEntry.value&&!sharePasswordBusy.value)void resolveShare(sharePasswordEntry.value)}
function keydown(e:KeyboardEvent){
  if((e.metaKey||e.ctrlKey)&&e.key.toLowerCase()==="k"){e.preventDefault();go("search");nextTick(()=>searchInput.value?.focus())}
  if(modal.value==="preview"&&(e.key==="ArrowLeft"||e.key==="ArrowRight")){e.preventDefault();navigatePreview(e.key==="ArrowLeft"?-1:1)}
  if(e.key==="Escape"){modal.value=null;selected.value=null;menuId.value=null;addMenu.value=false;clearSelection()}
}
onMounted(()=>{
  addEventListener("keydown",keydown);addEventListener("hashchange",openSharedItem);addEventListener("beforeunload",warnBeforeUnload);
  void openSharedItem();
  if(shareVisit.value)connectionState.value="offline";else{void loadInstalledVersion();void loadOfficialVersion();void bootstrapOwner()}
});onBeforeUnmount(()=>{thumbnailRun++;stopQRLogin();removeEventListener("keydown",keydown);removeEventListener("hashchange",openSharedItem);removeEventListener("beforeunload",warnBeforeUnload);if(toastTimer)clearTimeout(toastTimer);if(itemClickTimer)clearTimeout(itemClickTimer);releasePreviewUrl();for(const url of Object.values(thumbnailUrls.value))URL.revokeObjectURL(url)});
</script>

<template>
  <!-- A share link renders the shared item and nothing else. It must never fall
       through to the app shell: a visitor has no device identity, and the drive
       is not theirs to browse. There is no dismiss control -- a visitor has
       nowhere to go, and offering one only lands them on the pairing gate. -->
  <div v-if="shareVisit" class="owner-auth-shell">
    <div class="modal-backdrop">
      <section class="modal-card small-modal">
        <div class="modal-header"><div><p class="eyebrow">SHARED ITEM</p><h2>{{shareAccessBlocked?shareAccessError:(sharedVisitor?sharedVisitor.name:'Opening shared item')}}</h2></div></div>
        <template v-if="shareAccessBlocked">
          <p class="share-intro">{{shareAccessError}}</p>
        </template>
        <template v-else-if="sharePasswordPrompt">
          <p class="share-intro">This shared item is password protected. Ask whoever sent the link for its password.</p>
          <label class="field-label">Password<input v-model="sharePasswordEntry" type="password" autofocus autocomplete="off" @keydown.enter="submitSharePassword"/></label>
          <p v-if="shareAccessError" class="owner-auth-error" role="alert">{{shareAccessError}}</p>
          <div class="modal-footer">
            <button class="primary-button" :disabled="!sharePasswordEntry||sharePasswordBusy" @click="submitSharePassword">{{sharePasswordBusy?'Checking…':'Unlock'}}</button>
          </div>
        </template>
        <template v-else-if="sharedVisitor&&sharedVisitor.kind==='upload'">
          <p class="share-intro">Send files to this LifeDrive. You can add files here; you cannot see what the drive already holds.</p>
          <p class="field-help">Up to {{formatSize(sharedVisitor.maxBytes)}} per file · {{sharedVisitor.maxViewers-sharedVisitor.viewersUsed}} of {{sharedVisitor.maxViewers}} files left · expires {{formatShareExpiry(sharedVisitor.expiresAt)}}</p>
          <div v-if="linkUploads.length" class="link-upload-list" aria-live="polite">
            <div v-for="(entry,index) in linkUploads" :key="`${entry.name}-${index}`" class="link-upload-file" :class="entry.status">
              <div>
                <strong>{{entry.name}}</strong>
                <small>{{formatSize(entry.size)}} · {{entry.status==='sending'?`${entry.detail} ${entry.progress}%`:entry.detail}}</small>
                <span v-if="entry.status==='sending'" class="storage-track"><span :style="{width:`${entry.progress}%`}"></span></span>
              </div>
              <button v-if="!linkUploadBusy" class="icon-button" :aria-label="`Remove ${entry.name}`" @click="removeLinkUpload(index)"><X :size="16"/></button>
            </div>
          </div>
          <input ref="linkUploadInput" class="visually-hidden" type="file" multiple @change="chooseLinkUploads"/>
          <div class="modal-footer">
            <button :class="linkUploadPending?'secondary-button':'primary-button'" :disabled="linkUploadBusy" @click="linkUploadInput?.click()">{{linkUploads.length?'Add files':'Choose files'}}</button>
            <button v-if="linkUploadPending" class="primary-button" :disabled="linkUploadBusy" @click="sendLinkUploads"><Upload :size="17"/>{{linkUploadBusy?'Sending…':linkUploadRetry?`Try again (${linkUploadPending})`:`Upload ${linkUploadPending} file${linkUploadPending===1?'':'s'}`}}</button>
          </div>
        </template>
        <template v-else-if="sharedVisitor">
          <p class="share-intro">Shared from LifeDrive. This link works in any browser and does not require an account.</p>
          <p class="field-help">Opened by {{sharedVisitor.viewersUsed}} of {{sharedVisitor.maxViewers}} browsers · expires {{formatShareExpiry(sharedVisitor.expiresAt)}}</p>
          <div class="modal-footer">
            <!-- A folder browses in place: the node's directory index is a page to
                 navigate, and the back button returns here. A file still opens in
                 its own tab so the share card survives the download. -->
            <a class="primary-button" :href="sharedVisitor.url" :target="sharedVisitor.kind==='folder'?'_self':'_blank'" rel="noopener">{{sharedVisitor.kind==='folder'?'Browse folder':'Open file'}}</a>
          </div>
        </template>
        <template v-else>
          <p class="share-intro">Opening this shared item…</p>
        </template>
      </section>
    </div>
    <Transition name="toast"><div v-if="toast" class="toast-message"><Check :size="20"/>{{toast}}</div></Transition>
  </div>
  <div v-else-if="authState!=='authenticated'" class="owner-auth-shell">
    <section class="owner-auth-card" aria-labelledby="owner-auth-title">
      <div class="owner-auth-brand"><span class="brand-mark"><span class="brand-seed"></span></span><strong>Inoku</strong></div>
      <template v-if="authState==='checking'">
        <RefreshCw class="preview-spinner owner-auth-spinner" :size="30"/>
        <h1 id="owner-auth-title">Checking your owner session…</h1>
        <p>LifeDrive is confirming access with your Leither server.</p>
      </template>
      <div v-else class="owner-auth-device">
        <span class="owner-auth-shield"><ShieldCheck :size="29"/></span>
        <p class="eyebrow">YOUR LIFEDRIVE</p><h1 id="owner-auth-title">{{qrOpen?'Scan with your phone':ownerDevice?'Open with this device':'Pair this browser'}}</h1>
        <!-- Scanning replaces the identity file rather than sitting beside it:
             the two are alternatives, and showing both at once invites an owner
             to move a private key to a machine that no longer needs one. -->
        <template v-if="qrOpen">
          <p>Open LifeDrive on your phone and scan this code. Your phone signs a short pass for this browser; its key stays on the phone.</p>
          <label v-if="!nodeUrl()" class="field-label">Node id<input v-model="qrNodeId" spellcheck="false" autocomplete="off" placeholder="The node id LifeDrive setup printed"/></label>
          <p v-if="qrLocating" class="qr-locating" role="status"><RefreshCw :size="15" class="preview-spinner"/>Looking for your node…</p>
          <p v-if="authError&&!qrLocating" class="owner-auth-error" role="alert">{{authError}}</p>
          <canvas v-show="qrExpiresIn>0" ref="qrCanvas" class="qr-login-code" width="232" height="232"></canvas>
          <p v-if="qrExpiresIn>0" class="field-help">This code works for {{Math.floor(qrExpiresIn/60)}}:{{String(qrExpiresIn%60).padStart(2,'0')}} more.</p>
          <button v-if="qrExpiresIn<=0" class="primary-button owner-auth-submit" type="button" @click="startQRLogin"><Camera :size="17"/>Show the code</button>
          <button class="owner-auth-secondary" type="button" @click="closeQRLogin">Use an identity file instead</button>
        </template>
        <template v-else>
        <p v-if="ownerDevice"><strong>{{ownerDevice.label}}</strong> holds an approved Leither key. LifeDrive creates a short-lived signed pass locally; the private key never leaves this browser during sign-in.</p>
        <p v-else>Choose the device identity created during LifeDrive setup. It is imported once and protected by this browser for automatic sign-in.</p>
        <p v-if="authError" class="owner-auth-error" role="alert">{{authError}}</p>
        <button v-if="ownerDevice" class="primary-button owner-auth-submit" type="button" :disabled="authBusy" @click="submitOwnerLogin"><RefreshCw v-if="authBusy" class="preview-spinner" :size="17"/><LockKeyhole v-else :size="17"/>{{authBusy?'Verifying device…':'Open LifeDrive'}}</button>
        <button v-else class="primary-button owner-auth-submit" type="button" :disabled="authBusy" @click="chooseIdentityFile"><RefreshCw v-if="authBusy" class="preview-spinner" :size="17"/><LockKeyhole v-else :size="17"/>{{authBusy?'Importing…':'Choose identity file'}}</button>
        <button v-if="ownerDevice" class="owner-auth-secondary" type="button" @click="chooseIdentityFile">Use a different identity file</button>
        <button class="owner-auth-secondary" type="button" @click="toggleIdentityPaste">{{identityPasteOpen?'Use an identity file instead':'Paste the identity text instead'}}</button>
        <div v-if="identityPasteOpen" class="identity-paste">
          <label class="field-label">Identity text<textarea v-model="identityPaste" rows="5" spellcheck="false" autocomplete="off" placeholder='Paste the block setup printed, starting with { and ending with }'></textarea></label>
          <p class="field-help">Setup prints this on the server next to the file path. Copy the whole block and paste it here — no file transfer needed.</p>
          <button class="primary-button owner-auth-submit" type="button" :disabled="authBusy||!identityPaste.trim()" @click="submitPastedIdentity"><RefreshCw v-if="authBusy" class="preview-spinner" :size="17"/><LockKeyhole v-else :size="17"/>{{authBusy?'Pairing…':'Pair this browser'}}</button>
        </div>
        <button class="owner-auth-secondary" type="button" @click="openQRLogin">Sign in by scanning with your phone</button>
        <input ref="identityFileInput" class="visually-hidden" type="file" accept="application/json,.json" @change="onIdentityFile"/>
        </template>
        <small>Keep the original identity file as an offline recovery copy. To authorize another device, create a separate identity on the Leither server instead of copying this browser’s key.</small>
      </div>
    </section>
  </div>
  <div v-else class="app-shell" @click="closeFloatingMenus">
    <aside class="sidebar" :class="{'sidebar-open':mobileMenu}">
      <div class="brand-row"><button class="brand-mark" aria-label="Inoku home" @click="goHome"><span class="brand-seed"></span></button><button class="brand-name" @click="goHome">Inoku</button><button class="icon-button sidebar-close" aria-label="Close menu" @click="mobileMenu=false"><X :size="20"/></button></div>
      <nav class="primary-nav" aria-label="Primary navigation"><button v-for="n in nav" :key="n.id" class="nav-item" :class="{active:activeView===n.id}" @click="n.id==='files'?goHome():go(n.id)"><component :is="n.icon" :size="19"/><span>{{n.label}}</span><span v-if="n.badge" class="nav-badge">{{n.badge}}</span></button></nav>
      <div class="sidebar-spacer"></div><section class="storage-card"><div class="storage-title"><span>Local storage</span><span>{{formatSize(usedBytes)}} in this browser</span></div><div class="storage-track"><span :style="{width:`${Math.min(100,usedBytes/1e7)}%`}"></span></div><button @click="go('settings')">View storage <ChevronRight :size="14"/></button></section>
    </aside><div v-if="mobileMenu" class="sidebar-scrim" @click="mobileMenu=false"></div>
    <main class="main-shell">
      <header class="topbar"><button class="icon-button mobile-menu" aria-label="Open menu" @click="mobileMenu=true"><Menu :size="21"/></button><label class="global-search"><Search :size="18"/><input ref="searchInput" v-model="query" type="search" placeholder="Search your drive" aria-label="Search your drive" @focus="activeView='search'"/><kbd>⌘ K</kbd></label><div class="topbar-actions"><button v-if="updateAvailable" class="update-available-button" aria-label="Update available" @click="modal='update'"><ArrowUpFromLine :size="16"/><span>Update available</span></button><span class="connection-pill" :class="connectionState"><span></span>{{connectionLabel}}</span><button class="icon-button" aria-label="Help" @click="modal='help'"><CircleHelp :size="19"/></button><button class="avatar avatar-button" :class="{'avatar-has-image':ownerAvatarDataUrl}" aria-label="Open profile" @click="openProfile"><img v-if="ownerAvatarDataUrl" :src="ownerAvatarDataUrl" alt=""/><template v-else>{{ownerInitials}}</template></button></div></header>
      <div class="content-scroll">
        <section v-if="activeView==='files'" class="page page-files" @dragenter.prevent="onDriveDragEnter" @dragover.prevent="onDriveDragOver" @dragleave="onDriveDragLeave" @drop.prevent="onDriveDrop">
          <div v-if="driveDropActive" class="drive-drop-overlay"><span><Upload :size="38"/></span><strong>Drop to upload to {{currentFolder?.name??'Files'}}</strong><p>Files upload immediately. Folder structure is preserved.</p></div>
          <div class="files-topbar"><div class="files-title"><div><p class="eyebrow">MY DRIVE</p><h1>{{currentFolder?.name??'Files'}}</h1></div><button class="local-save-status" @click="modal='info'"><ShieldCheck :size="16"/><span>{{storageStatusLabel}}</span><ChevronRight :size="14"/></button></div><div class="welcome-actions"><div class="add-action-wrap" @click.stop><button class="primary-button" @click="addMenu=!addMenu"><Plus :size="18"/>Add <ChevronDown :size="15"/></button><div v-if="addMenu" class="add-menu"><button @click="openUpload"><Upload :size="17"/>Upload files</button><button @click="modal='folder';addMenu=false"><Folder :size="17"/>New folder</button><button @click="openRequestFiles(currentFolder)"><Link2 :size="17"/>Request files here</button></div></div></div></div>
          <div ref="filesHeading" class="browser-heading compact-browser-heading" tabindex="-1"><div class="breadcrumbs"><button @click="folderId=null">Home</button><template v-for="c in crumbs" :key="c.id"><ChevronRight :size="14"/><button @click="folderId=c.id">{{c.name}}</button></template><span class="folder-count">{{folderItems.length}} item{{folderItems.length===1?'':'s'}}</span></div><div class="browser-tools"><button class="icon-button" :disabled="folderLoading" aria-label="Refresh this folder" title="Refresh" @click="syncFromLeither()"><RefreshCw :size="16" :class="{'preview-spinner':connectionState==='connecting'}"/></button><button class="select-mode-button" :class="{active:selectionMode}" @click="selectionMode?clearSelection():beginSelection()">{{selectionMode?'Cancel':'Select'}}</button><label class="sort-control"><SlidersHorizontal :size="16"/><select v-model="sortBy" aria-label="Sort files"><option>Recently modified</option><option>Name</option><option>Size</option><option>Type</option></select></label><div class="view-toggle"><button aria-label="Grid view" :class="{active:viewMode==='grid'}" @click="viewMode='grid'"><Grid2X2 :size="17"/></button><button aria-label="List view" :class="{active:viewMode==='list'}" @click="viewMode='list'"><LayoutList :size="18"/></button></div></div></div>
          <FilePagination v-if="folderItems.length>25" :page="filePage" :page-size="filePageSize" :total="folderItems.length" @page="changeFilePage" @page-size="changeFilePageSize"/>
          <div v-if="selectionMode" class="selection-toolbar"><strong>{{selectedItems.length}} selected</strong><button class="text-button" @click="selectPage">{{pageSelected?'Deselect page':'Select page'}}</button><span></span><button :disabled="!selectedItems.length" @click="openBatchMove"><Move :size="16"/>Move</button><button :disabled="!selectedItems.length" @click="copySelected"><Copy :size="16"/>Copy</button><button class="selection-delete" :disabled="!selectedItems.length" @click="trashSelected"><Trash2 :size="16"/>Move to Trash</button></div>
          <div v-if="folderItems.length&&viewMode==='grid'" class="file-grid"><article v-for="item in pagedFolderItems" :key="item.id" class="file-card" tabindex="0" :aria-selected="selectionMode?selectedIds.has(item.id):undefined" :class="{selected:selectionMode?selectedIds.has(item.id):selected?.id===item.id,selecting:selectionMode}" @click="handleItemClick(item)" @dblclick.stop="handleItemDoubleClick(item)" @keydown.enter="handleItemActivate(item)"><div class="thumbnail" :class="[item.accent,fileVisualClass(item.name,item.kind,item.mimeType)]" :data-file-badge="fileBadge(item.name,item.kind,item.mimeType)"><button v-if="selectionMode" class="selection-check" :class="{checked:selectedIds.has(item.id)}" :aria-label="`${selectedIds.has(item.id)?'Deselect':'Select'} ${item.name}`" @click.stop="toggleSelection(item)"><Check v-if="selectedIds.has(item.id)" :size="15"/></button><img v-if="thumbnailUrls[item.id]" class="content-thumbnail" :src="thumbnailUrls[item.id]" :alt="item.name"/><component :is="fileIcon(item.name,item.kind,item.mimeType)" v-else-if="['folder','pdf','file'].includes(item.kind)" :size="48"/><span v-else-if="item.kind==='image'" class="landscape-shape"></span><span v-else-if="item.kind==='audio'" class="audio-wave"><i v-for="n in 9" :key="n"></i></span><span v-if="['video','audio'].includes(item.kind)" class="media-cover-play"><Play :size="21" fill="currentColor"/></span><button v-if="!selectionMode" class="card-menu visible" :aria-label="`More actions for ${item.name}`" @click.stop="menuId=menuId===item.id?null:item.id"><Ellipsis :size="18"/></button></div><div v-if="!selectionMode&&menuId===item.id" class="item-action-menu card-action-menu" role="menu" @click.stop="menuId=null"><button v-if="item.kind==='folder'" @click="openFolder(item)">Open</button><button @click="openShare(item)"><Link2 :size="16"/>Share</button><button v-if="item.kind==='folder'" @click="openRequestFiles(item)"><Upload :size="16"/>Request files</button><button v-if="item.kind!=='folder'" @click="download(item)">Download</button><button @click="openRename(item)">Rename</button><button @click="openMove(item)"><Move :size="16"/>Move</button><button @click="copyItem(item)"><Copy :size="16"/>Copy</button><button class="danger-menu-item" @click="trashItem(item)"><Trash2 :size="16"/>Move to Trash</button></div><div class="file-card-copy"><strong>{{item.name}}</strong><span>{{item.size}} · {{item.modified}}</span></div><span class="status-dot" :class="item.protected?'protected':'pending'"></span></article></div>
          <div v-else-if="folderItems.length" class="file-list"><div class="file-list-head"><span>Name</span><span>Modified</span><span>Size</span><span>Status</span></div><div v-for="item in pagedFolderItems" :key="item.id" class="file-row file-row-functional" :class="{selected:selectionMode&&selectedIds.has(item.id)}"><button class="row-main-button" :aria-pressed="selectionMode?selectedIds.has(item.id):undefined" @click="handleItemClick(item)" @dblclick.stop="handleItemDoubleClick(item)" @keydown.enter="handleItemActivate(item)"><span class="row-name"><span v-if="selectionMode" class="selection-check inline" :class="{checked:selectedIds.has(item.id)}"><Check v-if="selectedIds.has(item.id)" :size="13"/></span><span class="row-icon" :class="[item.accent,fileVisualClass(item.name,item.kind,item.mimeType)]" :data-file-badge="fileBadge(item.name,item.kind,item.mimeType)"><img v-if="thumbnailUrls[item.id]" class="row-thumbnail" :src="thumbnailUrls[item.id]" :alt="item.name"/><component v-else :is="fileIcon(item.name,item.kind,item.mimeType)" :size="28"/><span v-if="['video','audio'].includes(item.kind)" class="media-cover-play compact"><Play :size="10" fill="currentColor"/></span></span><strong>{{item.name}}</strong></span><span>{{item.modified}}</span><span>{{item.size}}</span><span class="row-status">{{item.protected?'Protected':'Pending'}}</span></button><button v-if="!selectionMode" class="icon-button row-more" :aria-label="`More actions for ${item.name}`" @click.stop="menuId=menuId===item.id?null:item.id"><MoreHorizontal :size="18"/></button><div v-if="!selectionMode&&menuId===item.id" class="item-action-menu list-menu" @click.stop="menuId=null"><button v-if="item.kind==='folder'" @click="openFolder(item)">Open</button><button @click="openShare(item)"><Link2 :size="16"/>Share</button><button v-if="item.kind==='folder'" @click="openRequestFiles(item)"><Upload :size="16"/>Request files</button><button v-if="item.kind!=='folder'" @click="download(item)">Download</button><button @click="openRename(item)">Rename</button><button @click="openMove(item)">Move</button><button @click="copyItem(item)">Copy</button><button class="danger-menu-item" @click="trashItem(item)">Move to Trash</button></div></div></div>
          <div v-else-if="folderLoading" class="empty-state roomy-empty" role="status"><RefreshCw :size="25" class="preview-spinner"/><p>Loading this folder…</p></div>
          <div v-else-if="folderLoadError" class="empty-state roomy-empty" role="status"><p>{{folderLoadError}}</p><button class="secondary-button" @click="syncFromLeither()">Try again</button></div>
          <div v-else class="empty-state roomy-empty"><span><Folder :size="25"/></span><h3>This folder is empty</h3><p>Upload a file or create a folder.</p><button class="primary-button" @click="openUpload"><Upload :size="17"/>Upload files</button></div>
          <FilePagination v-if="folderItems.length>25" :page="filePage" :page-size="filePageSize" :total="folderItems.length" @page="changeFilePage" @page-size="changeFilePageSize"/>
        </section>
        <section v-else-if="activeView==='search'" class="page inner-page"><div class="page-title-row"><div><p class="eyebrow">FIND A FILE</p><h1>Search</h1></div><button class="secondary-button" @click="filtersOpen=!filtersOpen"><SlidersHorizontal :size="17"/>Filters</button></div><label class="search-hero"><Search :size="24"/><input v-model="query" placeholder="Try a name or file type"/><button v-if="query" aria-label="Clear search" @click="query=''"><X :size="18"/></button></label><div class="filter-chips"><button :class="{active:kindFilter==='all'}" @click="setKindFilter('all')">Everything</button><button :class="{active:kindFilter==='image'}" @click="setKindFilter('image')">Photos</button><button :class="{active:kindFilter==='video'}" @click="setKindFilter('video')">Videos</button><button :class="{active:kindFilter==='pdf'}" @click="setKindFilter('pdf')">Documents</button><button :class="{active:kindFilter==='audio'}" @click="setKindFilter('audio')">Audio</button></div><div v-if="filtersOpen" class="search-filter-panel"><label>Protection<select v-model="protectionFilter"><option value="all">Any status</option><option value="protected">Protected</option><option value="pending">Pending</option></select></label><label>Sort<select v-model="sortBy"><option>Recently modified</option><option>Name</option><option>Size</option><option>Type</option></select></label><button class="text-button clear-filters" @click="resetFilters">Clear filters</button></div><p v-if="searchLoading" role="status">Loading files for search…</p><div class="results-heading"><h2>{{query?`${searchItems.length} results`:'Suggested from your drive'}}</h2></div><div class="search-results"><button v-for="item in searchItems" :key="item.id" class="search-result" @click="item.kind==='folder'?openFolder(item):openPreview(item)"><span class="result-thumb" :class="[item.accent,fileVisualClass(item.name,item.kind,item.mimeType)]" :data-file-badge="fileBadge(item.name,item.kind,item.mimeType)"><img v-if="thumbnailUrls[item.id]" :src="thumbnailUrls[item.id]" :alt="item.name"/><component v-else :is="fileIcon(item.name,item.kind,item.mimeType)" :size="28"/><span v-if="['video','audio'].includes(item.kind)" class="media-cover-play compact"><Play :size="10" fill="currentColor"/></span></span><span class="result-copy"><strong>{{item.name}}</strong><small>{{item.detail}}</small></span><ChevronRight :size="17"/></button><div v-if="!searchItems.length&&!searchLoading" class="empty-state"><h3>No files found</h3><p>Try another name or filter.</p></div></div></section>
        <section v-else-if="activeView==='transfers'" class="page inner-page"><div class="page-title-row"><div><p class="eyebrow">ACTIVITY</p><h1>Transfers</h1><p>Only uploads performed in this browser appear here.</p></div><button class="secondary-button" :disabled="!failedTransfers.length" @click="retry"><Upload :size="17"/>Upload failed file again</button></div><!-- Anonymous deliveries wait here rather than landing in the drive: a link
             handed to one person should not put files in a household's folders
             without anyone agreeing to them. -->
        <div v-if="pendingDeliveries.length" class="panel transfer-panel"><div class="panel-heading"><h2>Waiting for you</h2><span>{{pendingDeliveries.length}} sent over your links</span></div><article v-for="delivery in pendingDeliveries" :key="delivery.pending_path" class="transfer-row compact"><span class="transfer-type" :class="[accent(delivery.kind as Kind),fileVisualClass(delivery.display_name,delivery.kind as Kind)]" :data-file-badge="fileBadge(delivery.display_name,delivery.kind as Kind)"><component :is="fileIcon(delivery.display_name,delivery.kind as Kind)" :size="25"/></span><div class="transfer-main"><strong>{{delivery.display_name}}</strong><span>{{formatSize(delivery.plaintext_size)}} · for {{delivery.destination||'a link that no longer exists'}}</span></div><button class="text-button" :disabled="!!pendingBusy" @click="acceptDelivery(delivery)">Keep</button><button class="icon-button" aria-label="Discard this file" :disabled="!!pendingBusy" @click="rejectDelivery(delivery)"><X :size="17"/></button></article></div><div class="panel transfer-panel"><div class="panel-heading"><h2>In progress</h2><span>{{activeTransfers.length?`${activeTransfers.length} active`:'Idle'}}</span></div><article v-for="t in activeTransfers" :key="t.id" class="transfer-row compact"><span class="transfer-type" :class="[accent(t.kind),fileVisualClass(t.name,t.kind)]" :data-file-badge="fileBadge(t.name,t.kind)"><component :is="fileIcon(t.name,t.kind)" :size="25"/></span><div class="transfer-main"><div><strong>{{t.name}}</strong><span>{{t.detail}}</span></div><div class="progress-track"><span :style="{width:`${t.progress}%`}"></span></div><small>{{t.progress}}%</small></div><RefreshCw class="preview-spinner" :size="17"/></article><div v-if="!activeTransfers.length" class="empty-state"><h3>Nothing is being transferred</h3><p>New uploads will appear here while they are being saved.</p></div></div><div v-if="failedTransfers.length" class="panel transfer-panel completed-panel"><div class="panel-heading"><h2>Needs attention</h2></div><article v-for="t in failedTransfers" :key="t.id" class="transfer-row compact"><span class="transfer-type" :class="[accent(t.kind),fileVisualClass(t.name,t.kind)]" :data-file-badge="fileBadge(t.name,t.kind)"><component :is="fileIcon(t.name,t.kind)" :size="25"/></span><div class="transfer-main"><strong>{{t.name}}</strong><span>{{t.detail}}</span></div><button class="text-button" @click="retry">Choose again</button><button class="icon-button" aria-label="Remove transfer record" @click="removeTransfer(t)"><X :size="17"/></button></article></div><div class="panel transfer-panel completed-panel"><div class="panel-heading"><h2>Completed</h2><button :disabled="!completeTransfers.length" @click="clearCompleted">Clear history</button></div><article v-for="t in completeTransfers" :key="t.id" class="transfer-row compact"><span class="transfer-type" :class="[accent(t.kind),fileVisualClass(t.name,t.kind)]" :data-file-badge="fileBadge(t.name,t.kind)"><component :is="fileIcon(t.name,t.kind)" :size="25"/></span><div class="transfer-main"><strong>{{t.name}}</strong><span>{{t.detail}}</span></div><Check :size="17"/></article><div v-if="!completeTransfers.length" class="empty-state compact-empty"><p>No completed uploads in this browser.</p></div></div></section>
        <section v-else-if="activeView==='trash'" class="page inner-page"><div class="page-title-row"><div><p class="eyebrow">RECOVERY</p><h1>Trash</h1><p>Restore an item or remove it permanently.</p></div><button class="danger-quiet" :disabled="!trashItems.length" @click="emptyTrash"><Trash2 :size="17"/>Empty trash</button></div><div class="notice-card"><Info :size="18"/>Permanent deletion cannot be undone.</div><div class="panel trash-panel"><div class="file-list-head"><span>Name</span><span>Deleted</span><span>Size</span><span></span></div><div v-for="item in trashItems" :key="item.id" class="trash-row"><span class="row-name"><span class="row-icon" :class="[item.accent,fileVisualClass(item.name,item.kind,item.mimeType)]" :data-file-badge="fileBadge(item.name,item.kind,item.mimeType)"><component :is="fileIcon(item.name,item.kind,item.mimeType)" :size="23"/></span><span><strong>{{item.name}}</strong><small>{{item.detail}}</small></span></span><span>{{item.modified}}</span><span>{{item.size}}</span><span class="trash-actions"><button @click="restore(item)"><ArchiveRestore :size="16"/>Restore</button><button class="danger-text-button" @click="deleteForever(item)">Delete forever</button></span></div><div v-if="!trashItems.length" class="empty-state"><h3>Trash is empty</h3></div></div></section>
        <section v-else class="page inner-page settings-page">
          <div class="page-title-row"><div><p class="eyebrow">YOUR LIFEDRIVE</p><h1>Settings</h1><p>See how much space you are using and choose a storage limit.</p></div></div>
          <section class="panel storage-settings-panel">
            <div class="storage-overview">
              <div class="storage-overview-copy">
                <p class="eyebrow">STORAGE</p>
                <h2>{{storageSettings?`${formatSize(serverUsedBytes)} used`:`${formatSize(usedBytes)} in files`}}</h2>
                <p>
                  <template v-if="storageSettings">{{storageSettings.storage_max}} total · </template>
                  {{formatSize(usedBytes)}} in LifeDrive files · {{items.filter(i=>!i.trashedAt).length}} item{{items.filter(i=>!i.trashedAt).length===1?'':'s'}}
                </p>
              </div>
              <div class="storage-usage-ring" :style="{background:`conic-gradient(var(--terracotta) 0 ${Math.max(storageUsagePercent,1)}%, #e8e5dd ${Math.max(storageUsagePercent,1)}% 100%)`}">
                <div><strong>{{storageSettings?`${Math.round(storageUsagePercent)}%`:items.filter(i=>!i.trashedAt).length}}</strong><small>{{storageSettings?'used':'items'}}</small></div>
              </div>
            </div>
            <div v-if="storageSettings" class="capacity-summary">
              <div><strong>{{formatSize(serverUsedBytes)}} used</strong><span>{{storageSettings.storage_max}} limit</span></div>
              <div class="capacity-track"><span :style="{width:`${storageUsagePercent}%`}"></span></div>
            </div>
            <div class="storage-limit-section">
              <div class="storage-limit-heading"><div><p class="eyebrow">STORAGE LIMIT</p><h3>Maximum storage</h3></div><span v-if="storageSettings">{{storageSettings.storage_max}}</span></div>
              <div class="capacity-form">
                <label><span>Limit</span><div><input v-model="storageLimitGb" inputmode="numeric" pattern="[0-9]*" aria-label="Maximum storage in gigabytes"/><strong>GB</strong></div></label>
                <button class="primary-button" :disabled="storageBusy||!storageLimitGb" @click="saveStorageLimit"><RefreshCw v-if="storageBusy" class="preview-spinner" :size="16"/>{{storageSaving?'Saving…':storageBusy?'Loading…':'Save limit'}}</button>
              </div>
              <p class="capacity-note"><Info :size="17"/><span>This limit includes LifeDrive and any other data saved on this server.</span></p>
              <p v-if="storageRestartRequired" class="capacity-restart"><Check :size="17"/>Saved. Restart the server to use the new limit.</p>
              <p v-if="storageError" class="capacity-error">{{storageError}}</p>
            </div>
            <div class="settings-technical-link"><button class="text-button" @click="modal='info'"><Info :size="16"/>View technical details <ChevronRight :size="15"/></button></div>
          </section>
        </section>
      </div>
    </main>
    <aside v-if="selected" class="details-drawer" aria-label="File details"><div class="drawer-header"><span>Details</span><button class="icon-button" aria-label="Close details" @click="selected=null"><X :size="19"/></button></div><div class="detail-preview" :class="[selected.accent,fileVisualClass(selected.name,selected.kind,selected.mimeType)]" :data-file-badge="fileBadge(selected.name,selected.kind,selected.mimeType)"><img v-if="thumbnailUrls[selected.id]" :src="thumbnailUrls[selected.id]" :alt="selected.name"/><component v-else :is="fileIcon(selected.name,selected.kind,selected.mimeType)" :size="68"/><span v-if="['video','audio'].includes(selected.kind)" class="media-cover-play large"><Play :size="25" fill="currentColor"/></span></div><div class="drawer-body"><div class="detail-title"><component :is="fileIcon(selected.name,selected.kind,selected.mimeType)" :size="22"/><h2>{{selected.name}}</h2></div><p>{{selected.detail}}</p><div class="drawer-actions"><button v-if="selected.kind==='folder'" @click="openFolder(selected)"><Folder :size="17"/>Open</button><button v-else @click="openPreview(selected)"><Play :size="17"/>Preview</button><button v-if="selected.kind!=='folder'" @click="download(selected)"><Download :size="17"/>Download</button><button @click="openShare(selected)"><Link2 :size="17"/>Share</button><button aria-label="More file actions" @click.stop="menuId=menuId===selected.id?null:selected.id"><MoreHorizontal :size="17"/></button></div><div v-if="menuId===selected.id" class="drawer-action-list" @click.stop="menuId=null"><button @click="openRename(selected)">Rename</button><button @click="openMove(selected)">Move</button><button @click="copyItem(selected)">Copy</button><button class="danger-menu-item" @click="trashItem(selected)">Move to Trash</button></div><dl><div><dt>Kind</dt><dd>{{selected.kind}}</dd></div><div><dt>Size</dt><dd>{{selected.size}}</dd></div><div><dt>Modified</dt><dd>{{selected.modified}}</dd></div><div><dt>Location</dt><dd>{{itemLocation(selected)}}</dd></div></dl><button class="advanced-button" @click="modal='info'">Advanced details <ChevronDown :size="15"/></button></div></aside>

    <div v-if="modal" class="modal-backdrop" :class="{'preview-backdrop':modal==='preview'}" @click.self="modal=null">
      <section v-if="modal==='preview'" class="preview-modal" role="dialog" aria-modal="true" :aria-label="`Preview ${modalItem?.name??'file'}`">
        <header class="preview-header"><div><small>{{modalItem?.kind}} · {{modalItem?.size}}</small><h2>{{modalItem?.name}}</h2></div><div class="preview-header-actions"><button class="preview-action" @click="previewDetails"><Info :size="18"/>Details</button><button v-if="modalItem" class="preview-action" @click="download(modalItem)"><Download :size="18"/>Download</button><button v-if="modalItem" class="preview-action preview-more" :aria-label="`More actions for ${modalItem.name}`" @click.stop="menuId=menuId===modalItem.id?null:modalItem.id"><MoreHorizontal :size="20"/></button><div v-if="modalItem&&menuId===modalItem.id" class="item-action-menu preview-action-menu" @click.stop="menuId=null"><button @click="openShare(modalItem)"><Link2 :size="16"/>Share</button><button @click="openRename(modalItem)">Rename</button><button @click="openMove(modalItem)"><Move :size="16"/>Move</button><button @click="copyItem(modalItem)"><Copy :size="16"/>Copy</button><button class="danger-menu-item" @click="trashFromPreview"><Trash2 :size="16"/>Delete — move to Trash</button></div><button class="preview-close" aria-label="Close preview" @click="modal=null"><X :size="23"/></button></div></header>
        <div class="preview-stage">
          <div v-if="previewLoading" class="preview-placeholder"><RefreshCw class="preview-spinner" :size="32"/><strong>Opening preview…</strong></div>
          <img v-else-if="modalItem?.kind==='image'&&(previewUrl||thumbnailUrls[modalItem.id])" class="preview-image" :src="previewUrl||thumbnailUrls[modalItem.id]" :alt="modalItem.name"/>
          <video v-else-if="modalItem?.kind==='video'&&previewUrl" class="preview-video" :src="previewUrl" controls autoplay></video>
          <div v-else-if="modalItem?.kind==='audio'&&previewUrl" class="preview-audio"><span :class="modalItem.accent"><FileAudio :size="54"/></span><h3>{{modalItem.name}}</h3><audio :src="previewUrl" controls autoplay></audio></div>
          <iframe v-else-if="modalItem?.kind==='pdf'&&previewUrl" class="preview-pdf" :src="previewUrl" :title="modalItem.name"></iframe>
          <pre v-else-if="previewText!==null" class="preview-text">{{previewText}}</pre>
          <div v-else class="preview-placeholder" :class="[modalItem?.accent,fileVisualClass(modalItem?.name??'',modalItem?.kind??'file',modalItem?.mimeType)]" :data-file-badge="fileBadge(modalItem?.name??'',modalItem?.kind??'file',modalItem?.mimeType)"><component :is="fileIcon(modalItem?.name??'',modalItem?.kind??'file',modalItem?.mimeType)" :size="84"/><h3>{{modalItem?.name}}</h3><p v-if="modalItem?.demo">This sample shows how the preview opens. Its original file bytes are not stored in the demo.</p><p v-else>This file type does not have a browser preview. You can download it to open it in another app.</p><button v-if="modalItem" class="preview-download" @click="download(modalItem)"><Download :size="18"/>Download file</button></div>
          <button v-if="previewItems.length>1" class="preview-nav preview-previous" aria-label="Previous file" @click="navigatePreview(-1)"><ArrowLeft :size="24"/></button><button v-if="previewItems.length>1" class="preview-nav preview-next" aria-label="Next file" @click="navigatePreview(1)"><ArrowRight :size="24"/></button>
        </div>
        <footer class="preview-footer"><span>{{previewItems.findIndex(item=>item.id===modalItem?.id)+1}} of {{previewItems.length}} in {{modalItem?itemLocation(modalItem):'Home'}}</span><span>← → to browse · Esc to close</span></footer>
      </section>
      <section v-else-if="modal==='upload'" class="modal-card" role="dialog"><div class="modal-header"><div><p class="eyebrow">ADD TO {{currentFolder?.name?.toUpperCase()??'HOME'}}</p><h2>Upload files</h2></div><button class="icon-button" aria-label="Close" @click="modal=null"><X :size="19"/></button></div><input ref="fileInput" class="visually-hidden" type="file" multiple @change="onFileInput"/><div class="drop-zone" @dragover.prevent @drop.prevent="onDrop"><Upload :size="25"/><strong>Drop files here</strong><p>or choose from your device</p><button class="secondary-button" @click="chooseFiles">Choose files</button></div><div class="prepared-files"><div v-for="f in pendingFiles" :key="`${f.name}-${f.size}`" class="prepared-file"><span class="prepared-file-icon" :class="fileVisualClass(f.name,fileKind(f),f.type)" :data-file-badge="fileBadge(f.name,fileKind(f),f.type)"><component :is="fileIcon(f.name,fileKind(f),f.type)" :size="25"/></span><div><strong>{{f.name}}</strong><small>{{formatSize(f.size)}} · Ready</small></div><Check :size="18"/></div></div><div class="modal-footer"><button class="secondary-button" @click="modal=null">Cancel</button><button class="primary-button" :disabled="uploadRunning||!pendingFiles.length" @click="upload">Upload {{pendingFiles.length||''}} file{{pendingFiles.length===1?'':'s'}}</button></div></section>
      <section v-else-if="modal==='folder'" class="modal-card small-modal" role="dialog"><div class="modal-header"><h2>Create a folder</h2><button class="icon-button" aria-label="Close" @click="modal=null"><X :size="19"/></button></div><label class="field-label">Folder name<input v-model="folderName" autofocus placeholder="e.g. Childhood stories" @keydown.enter="createFolder"/></label><p class="field-help">Created inside {{currentFolder?.name??'Home'}}.</p><div class="modal-footer"><button class="secondary-button" @click="modal=null">Cancel</button><button class="primary-button" :disabled="!folderName.trim()" @click="createFolder">Create folder</button></div></section>
      <section v-else-if="modal==='rename'" class="modal-card small-modal" role="dialog"><div class="modal-header"><h2>Rename item</h2><button class="icon-button" aria-label="Close" @click="modal=null"><X :size="19"/></button></div><label class="field-label">Name<input v-model="editName" autofocus @keydown.enter="rename"/></label><div class="modal-footer"><button class="secondary-button" @click="modal=null">Cancel</button><button class="primary-button" @click="rename">Rename</button></div></section>
      <section v-else-if="modal==='move'" class="modal-card small-modal" role="dialog"><div class="modal-header"><h2>Move {{modalItem?.name}}</h2><button class="icon-button" aria-label="Close" @click="modal=null"><X :size="19"/></button></div><label class="field-label">Destination<select v-model="destination" :disabled="folderChoicesLoading"><option value="root">Home</option><option v-for="f in moveFolders" :key="f.id" :value="f.id">{{f.name}}</option></select></label><div class="modal-footer"><button class="secondary-button" @click="modal=null">Cancel</button><button class="primary-button" :disabled="folderChoicesLoading" @click="move">{{folderChoicesLoading?'Loading folders…':'Move'}}</button></div></section>
      <section v-else-if="modal==='batchMove'" class="modal-card small-modal" role="dialog"><div class="modal-header"><h2>Move {{selectedItems.length}} items</h2><button class="icon-button" aria-label="Close" @click="modal=null"><X :size="19"/></button></div><label class="field-label">Destination<select v-model="destination" :disabled="folderChoicesLoading"><option value="root">Home</option><option v-for="f in batchMoveFolders" :key="f.id" :value="f.id">{{f.name}}</option></select></label><p class="field-help">All selected items will move to the same folder.</p><div class="modal-footer"><button class="secondary-button" @click="modal=null">Cancel</button><button class="primary-button" :disabled="batchDestinationUnchanged||folderChoicesLoading" @click="moveSelected">{{folderChoicesLoading?'Loading folders…':'Move items'}}</button></div></section>
      <section v-else-if="modal==='share'" class="modal-card share-modal" role="dialog" aria-modal="true">
        <div class="modal-header"><div><p class="eyebrow">SECURE LINK</p><h2>Share {{modalItem?.name}}</h2></div><button class="icon-button" aria-label="Close" @click="modal=null"><X :size="19"/></button></div>
        <template v-if="!createdShare">
          <p class="share-intro">Choose when the link stops working and how many times the item can be downloaded.</p>
          <div class="share-settings">
            <label class="field-label">Expiry date<input v-model="shareExpiresAt" type="datetime-local" :min="localDateTime(Date.now()+60000)"/></label>
            <label class="field-label">Download limit<input v-model.number="shareMaxDownloads" type="number" min="1" max="10000" inputmode="numeric"/></label>
          </div>
          <button class="share-password-toggle" type="button" :aria-pressed="sharePasswordEnabled" @click="toggleSharePassword"><span class="switch-control" :class="{active:sharePasswordEnabled}"><span></span></span><span><strong>Require a password</strong><small>Optional · case-sensitive, 4-64 characters</small></span></button>
          <div v-if="sharePasswordEnabled" class="share-password-panel">
            <label class="field-label">Password<div class="share-password-control"><input v-model="sharePassword" aria-label="Share password" autocomplete="off" spellcheck="false" placeholder="4-64 characters"/><button type="button" class="secondary-button" @click="generateSharePassword"><RefreshCw :size="15"/>Generate</button></div></label>
          </div>
          <p class="field-help">This local preview link works only in this browser until Leither sharing rights are enabled.</p>
          <div class="modal-footer"><button class="secondary-button" @click="modal=null">Cancel</button><button class="primary-button" :disabled="!shareSettingsValid" @click="createShareLink">Create share link</button></div>
        </template>
        <template v-else>
          <div class="share-created"><span><Check :size="22"/></span><div><strong>Share link created</strong><p>Expires {{new Date(createdShare.expiresAt).toLocaleString()}} · {{createdShare.maxDownloads}} downloads</p></div></div>
          <label v-if="createdShare.password" class="field-label share-created-password">Password<div class="share-copy-control"><input :value="createdShare.password" readonly/><button type="button" class="secondary-button" @click="copySharePassword"><Copy :size="16"/>Copy</button></div></label>
          <p class="field-help">Anyone with the link{{createdShare.password?' and password':''}} can open this item until either limit is reached.</p>
          <label class="field-label share-link-bottom">Share link<div class="share-copy-control"><input :value="shareLink" readonly/><button type="button" class="primary-button" @click="copyLink"><Copy :size="16"/>Copy</button></div></label>
        </template>
      </section>
      <section v-else-if="modal==='requestFiles'" class="modal-card share-modal" role="dialog" aria-modal="true">
        <div class="modal-header"><div><p class="eyebrow">UPLOAD LINK</p><h2>Request files into {{modalItem?.name??'Home'}}</h2></div><button class="icon-button" aria-label="Close" @click="modal=null"><X :size="19"/></button></div>
        <template v-if="!shareLink">
          <p class="share-intro">Anyone with this link and its password can send files into this folder. They cannot browse, open or delete anything.</p>
          <div class="share-settings">
            <label class="field-label">Expiry date<input v-model="shareExpiresAt" type="datetime-local" :min="localDateTime(Date.now()+60000)"/></label>
            <label class="field-label">Size limit per file (MB)<input v-model.number="requestMaxMb" type="number" min="1" max="2048" inputmode="numeric"/></label>
          </div>
          <label class="field-label">File limit<input v-model.number="requestMaxUploads" type="number" min="1" max="1000" inputmode="numeric"/></label>
          <p class="field-help">The link stops accepting files once this many have arrived, however many people send them. The size limit applies to each file, up to 2048 MB (2 GB).</p>
          <div class="share-password-panel">
            <label class="field-label">Password (required)<div class="share-password-control"><input v-model="requestPassword" aria-label="Upload link password" autocomplete="off" spellcheck="false" placeholder="4-64 characters"/><button type="button" class="secondary-button" @click="generateRequestPassword"><RefreshCw :size="15"/>Generate</button></div></label>
          </div>
          <div class="modal-footer"><button class="secondary-button" @click="modal=null">Cancel</button><button class="primary-button" :disabled="!requestSettingsValid||requestBusy" @click="createRequestLink">{{requestBusy?'Creating…':'Create upload link'}}</button></div>
        </template>
        <template v-else>
          <div class="share-created"><span><Check :size="22"/></span><div><strong>Upload link created</strong><p>Up to {{requestMaxMb}} MB per file · {{requestMaxUploads}} files</p></div></div>
          <label class="field-label share-created-password">Password<div class="share-copy-control"><input :value="requestPassword" readonly/><button type="button" class="secondary-button" @click="copyRequestPassword"><Copy :size="16"/>Copy</button></div></label>
          <p class="field-help">Send the password separately from the link.</p>
          <label class="field-label share-link-bottom">Upload link<div class="share-copy-control"><input :value="shareLink" readonly/><button type="button" class="primary-button" @click="copyLink"><Copy :size="16"/>Copy</button></div></label>
        </template>
      </section>
      <section v-else-if="modal==='update'" class="modal-card update-modal" role="dialog" aria-modal="true" aria-labelledby="update-title">
        <div class="modal-header"><div><p class="eyebrow">LIFEDRIVE UPDATE</p><h2 id="update-title">Update your app</h2></div><button class="icon-button" aria-label="Close" @click="modal=null"><X :size="19"/></button></div>
        <div class="update-version-row"><span><small>Installed</small><strong>v{{currentVersionLabel}}</strong></span><ArrowRight :size="20"/><span class="latest-version"><small>Latest</small><strong>v{{updateManifest?.version}}</strong></span></div>
        <div class="update-intro"><ShieldCheck :size="21"/><div><strong>Your files stay in LifeDrive</strong><p>This updates the app code on your private node. Back up important data before maintaining the node.</p></div></div>
        <ol class="update-steps">
          <li><span>1</span><div><strong>Open Terminal</strong><p>Use Terminal on the device running LifeDrive, or connect to that device with SSH.</p></div></li>
          <li><span>2</span><div><strong>Run the LifeDrive update script</strong><p>This uploads and activates the newest official app package.</p><div class="update-command"><code>{{updateManifest?.command}}</code><button type="button" aria-label="Copy upgrade command" @click="copyUpdateCommand"><Copy :size="16"/>Copy</button></div></div></li>
          <li><span>3</span><div><strong>Return and reload</strong><p>Refresh this page after the script finishes. The update button disappears when the locally published app reports v{{updateManifest?.version}}.</p></div></li>
        </ol>
        <p class="update-help">The browser cannot safely install private-node software by itself, so this version requires one terminal command.</p>
        <div class="modal-footer"><button class="primary-button" @click="modal=null">Done</button></div>
      </section>
      <section v-else-if="modal==='help'" class="modal-card guide-modal" role="dialog"><div class="modal-header"><div><p class="eyebrow">BEGINNER'S GUIDE</p><h2>Using Inoku</h2></div><button class="icon-button" aria-label="Close" @click="modal=null"><X :size="19"/></button></div><div class="guide-status"><ShieldCheck :size="22"/><div><strong>{{connectionState==='connected'?'Your uploads are stored on LifeDrive':'Your files remain available locally'}}</strong><p>Completed uploads are committed to the LifeDrive File MiMei, and this browser keeps a local cache for fast previews.</p></div></div><div class="help-content guide-steps"><p><strong>Open content</strong><span>Click a folder to enter it. Click a file to preview it.</span></p><p><strong>See details</strong><span>Double-click an item or choose Details from its three-dot menu.</span></p><p><strong>Add and organize</strong><span>Choose Add to upload files or create a folder. Use Select for batch actions.</span></p><p><strong>Find anything</strong><span>Use Search or press ⌘K / Ctrl+K.</span></p></div><div class="modal-footer"><button class="secondary-button" @click="modal='info'">Protection details</button><button class="primary-button" @click="modal=null">Start using Inoku</button></div></section>
      <section v-else-if="modal==='profile'" class="modal-card profile-editor-modal" role="dialog" aria-modal="true" aria-labelledby="profile-title">
        <div class="modal-header profile-modal-header"><div><p class="eyebrow">YOUR PROFILE</p><h2 id="profile-title">Profile and account</h2></div><button class="icon-button" aria-label="Close" @click="modal=null"><X :size="19"/></button></div>
        <form class="profile-editor-form" @submit.prevent="saveProfile">
          <div class="profile-modal-scroll">
            <div class="profile-avatar-editor">
              <button class="profile-avatar-picker" type="button" aria-label="Choose profile picture" @click="chooseProfileAvatar">
                <img v-if="profileAvatarDataUrl" :src="profileAvatarDataUrl" alt="Profile picture preview"/>
                <span v-else>{{profileDraftInitials}}</span>
                <i><Camera :size="17"/></i>
              </button>
              <input ref="profileFileInput" class="visually-hidden" type="file" accept="image/jpeg,image/png,image/webp,image/gif,image/avif" @change="onProfileAvatar"/>
              <label class="field-label profile-display-name">Display name<input v-model="profileDisplayName" name="profile-display-name" autocomplete="nickname" autocapitalize="words" maxlength="80" placeholder="Name shown in LifeDrive"/></label>
            </div>
            <p v-if="profileAvatarError" class="profile-avatar-error" role="alert">{{profileAvatarError}}</p>
            <div class="profile-fields">
              <label class="field-label">Profile content<textarea v-model="profileBio" maxlength="500" rows="4" placeholder="A short introduction, family note, or anything you want to remember."></textarea><small>{{profileBio.length}} / 500</small></label>
            </div>
            <p v-if="profileSaveError" class="profile-save-error" role="alert">{{profileSaveError}}</p>
          </div>
          <div class="modal-footer profile-modal-footer"><button v-if="!demoMode" type="button" class="danger-quiet" @click="signOutOwner">Sign out</button><button v-if="!demoMode" type="button" class="danger-quiet" @click="forgetThisDevice">Forget this device</button><span></span><button type="button" class="secondary-button" @click="modal=null">Cancel</button><button type="submit" class="primary-button" :disabled="profileSaving||profileSavePending||!profileDisplayName.trim()"><RefreshCw v-if="profileSaving" class="preview-spinner" :size="16"/>{{profileSavePending?'Saving in background':profileSaving?'Saving…':'Save profile'}}</button></div>
        </form>
      </section>
      <section v-else class="modal-card" role="dialog"><div class="modal-header"><div><p class="eyebrow">LIFEDRIVE STATUS</p><h2>Technical details</h2></div><button class="icon-button" aria-label="Close" @click="modal=null"><X :size="19"/></button></div><div class="technical-grid"><div><small>App version</small><strong>{{currentVersionLabel?`v${currentVersionLabel}`:'Unavailable'}}</strong></div><div><small>Leither app ID</small><strong>{{LIFEDRIVE_APP_ID}}</strong></div><div><small>Bound node</small><strong>{{nodeId||'Not bound'}}</strong></div><div><small>Node address</small><strong>{{nodeUrl()||'Not resolved'}}</strong></div><div><small>Server storage</small><strong>Private local File MiMei</strong></div><div><small>Public address</small><strong>{{ownerSession?.publicUsername?`@${ownerSession.publicUsername}`:'—'}}</strong></div><div><small>Device key</small><strong>{{ownerSession?`${ownerSession.deviceLabel} · ${ownerSession.uid}`:'—'}}</strong></div><div><small>User profile MiMei</small><strong>{{activeProfile?.mid||'—'}}</strong></div><div><small>Drive MiMei</small><strong>{{ownerMid||'—'}}</strong></div></div><div class="modal-footer"><button class="primary-button" @click="modal=null">Done</button></div></section>
    </div>
    <Transition name="toast"><div v-if="toast" class="toast-message"><Check :size="20"/>{{toast}}</div></Transition>
    <nav class="mobile-bottom-nav"><button v-for="n in nav" :key="n.id" :class="{active:activeView===n.id}" @click="n.id==='files'?goHome():go(n.id)"><component :is="n.icon" :size="19"/><span>{{n.label}}</span></button></nav>
  </div>
</template>
