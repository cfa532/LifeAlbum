<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref } from "vue";
import { ArrowLeft, ArrowRight, Download, Folder, RefreshCw, X } from "lucide-vue-next";
import { liveShareClient, liveShareError } from "./liveNetworkShares";
import { isPublicShareGateway, nodeHTTPSDownloadOrigin, relayDownloadUrl, startNodeDownload } from "./leitherRuntime";
import { ZipTooLarge } from "./zipArchive";
import { t } from "./i18n";
import SharedFileListing from "./SharedFileListing.vue";
import { useSharedImages } from "./sharedImageCache";
import { sharedImagePreview } from "./sharedImagePreview";
import { fileKind, formatSize, unsupportedBrowserVideo } from "./fileVisuals";
import { canStreamNetworkMedia, downloadNetworkEntry, networkFileMime, type NetworkDrive, type NetworkEntry } from "./networkDrives";
import { streamNetworkMedia } from "./networkMedia";
import MediaDownloadProgress from "./MediaDownloadProgress.vue";
import ZoomableImage from "./ZoomableImage.vue";
import type { DownloadProgress } from "./mediaDownload";
import { onSharedFolderPop, pushSharedFolder, sharedFolderPath } from "./sharedFolderHistory";
type DiskFile = {createWritable():Promise<{write(bytes:Uint8Array):Promise<void>;close():Promise<void>;abort():Promise<void>}>};
type DiskFolder = {getDirectoryHandle(name:string,options?:{create?:boolean}):Promise<DiskFolder>;getFileHandle(name:string,options:{create:boolean}):Promise<DiskFile>};
const chooseFolder=(window as Window & {showDirectoryPicker?: (options:{mode:"readwrite"})=>Promise<DiskFolder>}).showDirectoryPicker;
const canSaveFolder=window.isSecureContext&&!!chooseFolder;
const props=defineProps<{token:string;password:string;name:string;folder:boolean}>();
const client=liveShareClient(props.token,props.password);
const publicShare=isPublicShareGateway();
const entries=ref<NetworkEntry[]>([]),currentPath=ref("/"),loading=ref(false),error=ref(""),busy=ref("");
const rootFile=ref<NetworkEntry|null>(null),preview=ref<{name:string;kind:string;url:string}|null>(null),media=ref<HTMLMediaElement|null>(null);
const previewLoading=ref(false),previewError=ref(""),orderedEntries=ref<NetworkEntry[]>([]);
const directProgress=ref<number|null|undefined>(undefined),streamWaiting=ref(false);
const images=useSharedImages<NetworkEntry>(collectPreview,sharedImagePreview(props.token,props.password));
const imageUrl=(entry:NetworkEntry)=>images.urls.value[images.key(entry)]??"";
const lifetime=new AbortController();let listingRun=0,previewRun=0,stopMedia:(()=>void)|undefined,stopFolderHistory:(()=>void)|undefined;
let transfer:AbortController|undefined,previewRead:AbortController|undefined;
const previewFiles=computed(()=>orderedEntries.value.filter(entry=>!entry.folder));
const previewIndex=computed(()=>previewFiles.value.findIndex(entry=>entry.name===preview.value?.name));
const downloadProgress=computed(()=>{
 if(streamWaiting.value&&!previewError.value)return 1;
 if(directProgress.value!==undefined)return directProgress.value;
 const entry=previewFiles.value[previewIndex.value]??rootFile.value;
 return preview.value&&entry?images.downloads.value[images.key(entry)]:undefined;
});
async function navigatePreview(direction:number){const list=previewFiles.value;if(list.length)await open(list[(previewIndex.value+direction+list.length)%list.length])}
function previewKeydown(event:KeyboardEvent){
 if(!preview.value||(event.target as HTMLElement).closest("input,textarea,video,audio"))return;
 if(event.key==='Escape'){event.preventDefault();releasePreview()}
 if(event.key==='ArrowLeft'||event.key==='ArrowRight'){event.preventDefault();void navigatePreview(event.key==='ArrowLeft'?-1:1)}
}
function up(){history.back()}
const pieces=computed(()=>currentPath.value.split("/").filter(Boolean));
const currentFolder=computed<NetworkEntry>(()=>({name:pieces.value.at(-1)||props.name,path:currentPath.value,folder:true,size:0,version:""}));
// push records a folder opened from the list (sharedFolderHistory.ts); Back and Forward
// arrive through popstate and only show the folder their entry holds.
async function browse(path:string,push=false){
 if(busy.value)return;
 const run=++listingRun;loading.value=true;error.value="";
 try{const list=await client.browse(path,lifetime.signal);if(run!==listingRun)return;entries.value=list;currentPath.value=path;if(push)pushSharedFolder(path)}
 catch(e){if(run===listingRun)error.value=liveShareError(e)}finally{if(run===listingRun)loading.value=false}
}
function releasePreview(){previewRun++;streamWaiting.value=false;directProgress.value=undefined;previewRead?.abort();previewRead=undefined;stopMedia?.();stopMedia=undefined;if(preview.value?.url&&preview.value.kind!=="image")URL.revokeObjectURL(preview.value.url);preview.value=null}
async function collectPreview(entry:NetworkEntry,signal:AbortSignal,progress?:DownloadProgress){
 const max=fileKind(entry.name)==="image"?128*1024*1024:32*1024*1024;
 if(!Number.isSafeInteger(entry.size)||entry.size<0||entry.size>max)throw new Error(t("This file is too large for this preview. Download it instead."));
 const parts:Uint8Array<ArrayBuffer>[]=[];
 progress?.(0,entry.size);
 for(let offset=0;offset<entry.size;){const part=await client.read(entry,offset,4*1024*1024,signal);parts.push(part);offset+=part.length;progress?.(offset,entry.size);}
 // Re-check even for an empty file, and discard mixed or replaced content.
 const stat=await client.stat(entry.path,signal);if(stat.folder||stat.version!==entry.version)throw new Error("lifedrive.share.changed");
 return new Blob(parts,{type:networkFileMime(entry.name)});
}
async function open(entry:NetworkEntry){
 if(entry.folder){releasePreview();await browse(entry.path,true);return}
 if(transfer)return;
 releasePreview();error.value="";previewError.value="";
 const kind=fileKind(entry.name),run=previewRun;
 preview.value={name:entry.name,kind,url:kind==='image'?imageUrl(entry):""};
 if(unsupportedBrowserVideo(entry.name)){
  previewLoading.value=false;
  previewError.value=t("This browser cannot play this media format. Download it instead.");
  return;
 }
 previewLoading.value=true;
 try{
  if((kind==='video'||kind==='audio')&&canStreamNetworkMedia(entry.name)){
   streamWaiting.value=true;await nextTick();if(run!==previewRun||!media.value)return;
   stopMedia=streamNetworkMedia(media.value,{} as NetworkDrive,entry,message=>{if(run===previewRun){previewError.value=message;streamWaiting.value=false}},client.read);
  }else if(kind==='image'){
   const url=await images.get(entry,true);
   if(run===previewRun&&preview.value)preview.value.url=url;
  }else if(kind==='audio'||kind==='pdf'){
   previewRead=new AbortController();directProgress.value=0;
   const blob=await collectPreview(entry,previewRead.signal,(received,total)=>{if(run===previewRun)directProgress.value=total>0?Math.min(1,received/total):null});
   if(run!==previewRun)return;
   preview.value={name:entry.name,kind,url:URL.createObjectURL(blob)};
  }else if(preview.value)preview.value.kind='file';
 }catch(e){
  if(run!==previewRun||(e as Error).name==='AbortError')return;
  streamWaiting.value=false;previewError.value=t("This file could not be opened from LifeDrive.");
 }finally{if(run===previewRun){previewLoading.value=false;directProgress.value=undefined}}
}
function downloadPreview(){const entry=previewFiles.value[previewIndex.value]??rootFile.value;if(entry)void download(entry)}
// A node with an HTTPS download port (a certificate of its own) streams the file,
// or the folder as a ZIP64, straight to the browser: no size limit, and it resumes.
// Without one, the download is assembled in this browser from the share's bounded
// reads -- the same reads previews and video use -- each one short LifeDrive call on
// the sender's Leither port, so other requests on that node keep running between
// them; a folder ZIP then stops at 4 GiB. (A single streaming entry on the Leither
// port held the node's LifeDrive application for the whole download.) On the HTTPS
// gateway those reads would pass through Cloudflare, so there a node without an
// HTTPS port reports that no direct route is available.
async function download(entry:NetworkEntry){
 if(transfer)return;
 const controller=new AbortController();transfer=controller;error.value="";busy.value=t("Preparing file…");
 try{
  const origin=await nodeHTTPSDownloadOrigin(controller.signal);
  if(origin){
   const ticket=await client.download(entry,controller.signal);
   controller.signal.throwIfAborted();
   startNodeDownload(relayDownloadUrl(origin,ticket.ticket),ticket.name);
   return;
  }
  if(publicShare){error.value=t("No public download address is available.");return}
  await downloadNetworkEntry(client,entry,message=>{busy.value=message},controller.signal);
 }
 catch(e){if(!controller.signal.aborted)error.value=e instanceof ZipTooLarge?t("This folder is too large for one ZIP file. Download its subfolders separately."):liveShareError(e)}
 finally{transfer=undefined;busy.value=""}
}
// Where the browser supports it, preserve the directory tree and save one
// file at a time. Each write consumes one bounded range; no archive or full
// file buffer is involved. Completed files survive a later cancellation.
async function saveFolder(entry:NetworkEntry){
 if(transfer||!chooseFolder)return;
 const controller=new AbortController();transfer=controller;error.value="";busy.value=t("Preparing file…");
 try{
  const destination=await chooseFolder.call(window,{mode:"readwrite"});controller.signal.throwIfAborted();
  // Use a new root instead of overwriting an earlier download.
  let name=entry.name,index=1;
  while(true){
   try{await destination.getDirectoryHandle(name);name=`${entry.name} (${++index})`}
   catch(e){if((e as Error).name==="TypeMismatchError"){name=`${entry.name} (${++index})`;continue}if((e as Error).name!=="NotFoundError")throw e;break}
  }
  const root=await destination.getDirectoryHandle(name,{create:true});
  async function walk(source:NetworkEntry,target:DiskFolder):Promise<void>{
   controller.signal.throwIfAborted();
   for(const child of await client.browse(source.path,controller.signal)){
    controller.signal.throwIfAborted();
    if(child.folder){
     try{await target.getDirectoryHandle(child.name);throw new Error(t("An item with that name already exists here."))}
     catch(e){if((e as Error).name!=="NotFoundError")throw e}
     await walk(child,await target.getDirectoryHandle(child.name,{create:true}));continue;
    }
    try{await target.getFileHandle(child.name,{create:false});throw new Error(t("An item with that name already exists here."))}
    catch(e){if((e as Error).name!=="NotFoundError")throw e}
    const handle=await target.getFileHandle(child.name,{create:true}),writer=await handle.createWritable();
    try{
     for(let offset=0;offset<child.size;){
      const part=await client.read(child,offset,4*1024*1024,controller.signal);
      await writer.write(part);offset+=part.length;
      busy.value=t("Downloading {0} · {1}%",child.name,Math.round(offset/child.size*100));
     }
     const stat=await client.stat(child.path,controller.signal);
     if(stat.folder||stat.version!==child.version)throw new Error("lifedrive.share.changed");
     controller.signal.throwIfAborted();await writer.close();
    }catch(e){await writer.abort();throw e}
   }
  }
  await walk(entry,root);
 }catch(e){if(!controller.signal.aborted&&(e as Error).name!=="AbortError")error.value=(e as Error).message===t("An item with that name already exists here.")?(e as Error).message:liveShareError(e)}
 finally{transfer=undefined;busy.value=""}
}
onMounted(async()=>{
 window.addEventListener("keydown",previewKeydown);
 // The page's Back is the browser's Back, so the two never disagree about the folder shown.
 if(props.folder){stopFolderHistory=onSharedFolderPop(path=>{releasePreview();void browse(path)});await browse(sharedFolderPath());return}
 loading.value=true;
 try{const info=await client.stat("/",lifetime.signal);rootFile.value={name:props.name,path:"/",folder:false,size:info.size,version:info.version};if(info.folder)throw new Error("lifedrive.share.changed")}
 catch(e){error.value=liveShareError(e)}finally{loading.value=false}
 // A shared picture, video, recording or PDF opens in its preview at once, as a
 // published one plays on its page; closing it leaves Open file and Download.
 if(rootFile.value&&["image","video","audio","pdf"].includes(fileKind(rootFile.value.name)))void open(rootFile.value);
});
onBeforeUnmount(()=>{stopFolderHistory?.();window.removeEventListener("keydown",previewKeydown);lifetime.abort();transfer?.abort();releasePreview()});
</script>
<template>
 <div class="live-network-share">
  <div v-if="folder" class="live-share-toolbar">
   <button class="secondary-button" :disabled="currentPath==='/'||loading||!!busy" @click="up">
    <ArrowLeft :size="16"/>{{t("Back")}}
   </button>
   <strong>{{pieces.join(' / ')||name}}</strong>
   <button class="icon-button" :disabled="loading||!!busy" :aria-label="t('Refresh')" @click="browse(currentPath)">
    <RefreshCw :size="17"/>
   </button>
   <button v-if="canSaveFolder&&!publicShare" class="secondary-button" :disabled="loading||!!busy" @click="saveFolder({name:pieces.at(-1)||name,path:currentPath,folder:true,size:0,version:''})">
    <Folder :size="16"/>{{t("Save folder")}}
   </button>
   <button class="primary-button" :disabled="loading||!!busy" @click="download(currentFolder)">
    <Download :size="16"/>{{t("Download ZIP")}}
   </button>
  </div>
  <p v-if="loading" role="status">{{t("Loading…")}}</p>
  <p v-if="error" class="capacity-error" role="alert">{{error}}</p>
  <p v-if="busy" role="status">{{busy}} <button class="text-button" @click="transfer?.abort();previewRead?.abort()">{{t("Cancel")}}</button></p>
  <SharedFileListing v-if="folder&&!loading" :entries="entries" :load-image="(entry,signal)=>images.get(entry,false,signal)" :image-url="imageUrl" :disabled="!!transfer" @open="open" @download="download" @order="orderedEntries=$event"/>
  <p v-if="folder&&!loading&&!entries.length">{{t("This folder is empty.")}}</p>
  <div v-if="rootFile" class="modal-footer"><button class="secondary-button" :disabled="!!busy" @click="open(rootFile)">{{t("Open file")}}</button><button class="primary-button" :disabled="!!busy" @click="download(rootFile)"><Download :size="17"/>{{t("Download")}} · {{formatSize(rootFile.size)}}</button></div>
  <Teleport to="body"><div v-if="preview" class="modal-backdrop preview-backdrop shared-preview-backdrop" @click.self="releasePreview"><section class="preview-modal" role="dialog" aria-modal="true" :aria-label="preview.name"><header class="preview-header"><strong>{{preview.name}}</strong><div class="preview-header-actions"><button class="preview-action" :disabled="!!transfer" @click="downloadPreview"><Download :size="18"/>{{t("Download")}}</button><button class="preview-close" :aria-label="t('Close preview')" @click="releasePreview"><X :size="23"/></button></div></header><div class="preview-stage"><div v-if="previewError" class="preview-placeholder"><h3>{{preview.name}}</h3><p>{{previewError}}</p></div><div v-else-if="previewLoading&&!preview.url&&!['video','audio'].includes(preview.kind)" class="preview-placeholder"><template v-if="downloadProgress === undefined"><RefreshCw class="preview-spinner" :size="32"/><strong>{{t("Opening preview…")}}</strong></template></div><video v-else-if="preview.kind==='video'" ref="media" class="preview-video" controls playsinline autoplay @waiting="streamWaiting=true" @canplay="streamWaiting=false" @playing="streamWaiting=false" @error="streamWaiting=false"/><div v-else-if="preview.kind==='audio'" class="preview-audio"><audio ref="media" :src="preview.url||undefined" controls autoplay @waiting="streamWaiting=true" @canplay="streamWaiting=false" @playing="streamWaiting=false" @error="streamWaiting=false"/></div><iframe v-else-if="preview.kind==='pdf'" class="preview-pdf" :src="preview.url" :title="preview.name"/><div v-else-if="preview.kind==='file'" class="preview-placeholder"><h3>{{preview.name}}</h3><p>{{t("This file type does not have a browser preview. You can download it to open it in another app.")}}</p><button class="secondary-button" :disabled="!!busy" @click="downloadPreview"><Download :size="17"/>{{t("Download")}}</button></div><ZoomableImage v-else class="preview-image" :src="preview.url" :alt="preview.name"/><MediaDownloadProgress v-if="preview.kind!=='video' && downloadProgress !== undefined" :value="downloadProgress"/><button v-if="previewFiles.length>1" class="preview-nav preview-previous" :aria-label="t('Previous file')" @click="navigatePreview(-1)"><ArrowLeft :size="24"/></button><button v-if="previewFiles.length>1" class="preview-nav preview-next" :aria-label="t('Next file')" @click="navigatePreview(1)"><ArrowRight :size="24"/></button></div><footer class="preview-footer"><span>{{t("{0} of {1} in {2}",previewIndex+1,previewFiles.length,pieces.at(-1)||name)}}</span><span>{{t("← → to browse · Esc to close")}}</span></footer></section></div></Teleport>
 </div>
</template>
