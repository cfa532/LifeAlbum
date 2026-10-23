<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref } from "vue";
import { ArrowLeft, ArrowRight, Download, Folder, RefreshCw, X } from "lucide-vue-next";
import { liveShareClient, liveShareError } from "./liveNetworkShares";
import { t } from "./i18n";
import { fileIcon, fileVisualClass, fileKind, formatSize } from "./fileVisuals";
import { canStreamNetworkMedia, networkFileMime, type NetworkDrive, type NetworkEntry } from "./networkDrives";
import { streamNetworkMedia } from "./networkMedia";
type DiskFile = {createWritable():Promise<{write(bytes:Uint8Array):Promise<void>;close():Promise<void>;abort():Promise<void>}>};
type DiskFolder = {getDirectoryHandle(name:string,options?:{create?:boolean}):Promise<DiskFolder>;getFileHandle(name:string,options:{create:boolean}):Promise<DiskFile>};
const chooseFolder=(window as Window & {showDirectoryPicker?: (options:{mode:"readwrite"})=>Promise<DiskFolder>}).showDirectoryPicker;
const canSaveFolder=window.isSecureContext&&!!chooseFolder;
const props=defineProps<{token:string;password:string;name:string;folder:boolean}>();
const client=liveShareClient(props.token,props.password);
const entries=ref<NetworkEntry[]>([]),currentPath=ref("/"),loading=ref(false),error=ref(""),busy=ref("");
const rootFile=ref<NetworkEntry|null>(null),preview=ref<{name:string;kind:string;url:string}|null>(null),media=ref<HTMLMediaElement|null>(null);
const lifetime=new AbortController();let listingRun=0,previewRun=0,stopMedia:(()=>void)|undefined;
let transfer:AbortController|undefined,previewRead:AbortController|undefined;
const previewFiles=computed(()=>entries.value.filter(entry=>!entry.folder));
const previewIndex=computed(()=>previewFiles.value.findIndex(entry=>entry.name===preview.value?.name));
async function navigatePreview(direction:number){const list=previewFiles.value;if(list.length)await open(list[(previewIndex.value+direction+list.length)%list.length])}
function previewKeydown(event:KeyboardEvent){
 if(!preview.value||(event.target as HTMLElement).closest("input,textarea,video,audio"))return;
 if(event.key==='Escape'){event.preventDefault();releasePreview()}
 if(event.key==='ArrowLeft'||event.key==='ArrowRight'){event.preventDefault();void navigatePreview(event.key==='ArrowLeft'?-1:1)}
}
const parent=computed(()=>currentPath.value.slice(0,currentPath.value.lastIndexOf("/"))||"/");
const pieces=computed(()=>currentPath.value.split("/").filter(Boolean));
async function browse(path:string){
 if(busy.value)return;
 const run=++listingRun;loading.value=true;error.value="";
 try{const list=await client.browse(path,lifetime.signal);if(run!==listingRun)return;entries.value=list;currentPath.value=path}
 catch(e){if(run===listingRun)error.value=liveShareError(e)}finally{if(run===listingRun)loading.value=false}
}
function releasePreview(){previewRun++;previewRead?.abort();previewRead=undefined;stopMedia?.();stopMedia=undefined;if(preview.value?.url)URL.revokeObjectURL(preview.value.url);preview.value=null}
async function collectPreview(entry:NetworkEntry,signal:AbortSignal){
 const max=32*1024*1024;
 if(!Number.isSafeInteger(entry.size)||entry.size<0||entry.size>max)throw new Error(t("This file is too large for this preview. Download it instead."));
 const parts:Uint8Array<ArrayBuffer>[]=[];
 for(let offset=0;offset<entry.size;){const part=await client.read(entry,offset,4*1024*1024,signal);parts.push(part);offset+=part.length;busy.value=t("Downloading {0} · {1}%",entry.name,Math.round(offset/entry.size*100))}
 // Re-check even for an empty file, and discard mixed or replaced content.
 const stat=await client.stat(entry.path,signal);if(stat.folder||stat.version!==entry.version)throw new Error("lifedrive.share.changed");
 return new Blob(parts,{type:networkFileMime(entry.name)});
}
async function open(entry:NetworkEntry){
 if(entry.folder){await browse(entry.path);return}
 if(busy.value)return;
 releasePreview();error.value="";
 const kind=fileKind(entry.name),run=previewRun;
 try{
  if((kind==='video'||kind==='audio')&&canStreamNetworkMedia(entry.name)){
   preview.value={name:entry.name,kind,url:""};await nextTick();if(run!==previewRun||!media.value)return;
   stopMedia=streamNetworkMedia(media.value,{} as NetworkDrive,entry,message=>{error.value=message;releasePreview()},client.read);
  }else if(kind==='image'||kind==='audio'||kind==='pdf'){
   busy.value=t("Preparing file…");previewRead=new AbortController();const blob=await collectPreview(entry,previewRead.signal);if(run!==previewRun)return;
   preview.value={name:entry.name,kind,url:URL.createObjectURL(blob)};
  }else preview.value={name:entry.name,kind:"file",url:""};
 }catch(e){if((e as Error).name==="AbortError")return;error.value=e instanceof Error&&e.message===t("This file is too large for this preview. Download it instead.")?e.message:liveShareError(e);releasePreview()}
 finally{busy.value=""}
}
function downloadPreview(){const entry=previewFiles.value[previewIndex.value]??rootFile.value;if(entry)void download(entry)}
async function download(entry:NetworkEntry){
 if(transfer)return;
 const controller=new AbortController();transfer=controller;error.value="";busy.value=t("Preparing file…");
 try{
  const download=await client.download(entry,controller.signal);
  controller.signal.throwIfAborted();
  const link=document.createElement("a");link.href=download.url;link.download=download.name;link.referrerPolicy="no-referrer";
  document.body.append(link);link.click();link.remove();
 }catch(e){if(!controller.signal.aborted)error.value=liveShareError(e)}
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
 if(props.folder){await browse("/");return}
 loading.value=true;
 try{const info=await client.stat("/",lifetime.signal);rootFile.value={name:props.name,path:"/",folder:false,size:info.size,version:info.version};if(info.folder)throw new Error("lifedrive.share.changed")}
 catch(e){error.value=liveShareError(e)}finally{loading.value=false}
});
onBeforeUnmount(()=>{window.removeEventListener("keydown",previewKeydown);lifetime.abort();transfer?.abort();releasePreview()});
</script>
<template>
 <div class="live-network-share">
  <div v-if="folder" class="live-share-toolbar"><button class="secondary-button" :disabled="currentPath==='/'||loading||!!busy" @click="browse(parent)"><ArrowLeft :size="16"/>{{t("Back")}}</button><strong>{{pieces.join(' / ')||name}}</strong><button class="icon-button" :disabled="loading||!!busy" :aria-label="t('Refresh')" @click="browse(currentPath)"><RefreshCw :size="17"/></button><button v-if="canSaveFolder" class="secondary-button" :disabled="loading||!!busy" @click="saveFolder({name:pieces.at(-1)||name,path:currentPath,folder:true,size:0,version:''})"><Folder :size="16"/>{{t("Save folder")}}</button><button v-if="!canSaveFolder" class="secondary-button" :disabled="loading||!!busy" @click="download({name:pieces.at(-1)||name,path:currentPath,folder:true,size:0,version:''})"><Download :size="16"/>{{t("Download ZIP")}}</button></div>
  <p v-if="loading" role="status">{{t("Loading…")}}</p>
  <p v-if="error" class="capacity-error" role="alert">{{error}}</p>
  <p v-if="busy" role="status">{{busy}} <button class="text-button" @click="transfer?.abort();previewRead?.abort()">{{t("Cancel")}}</button></p>
  <div v-if="folder&&!loading" class="file-grid shared-file-grid"><article v-for="entry in entries" :key="entry.path" class="file-card shared-file-card"><button class="shared-network-open" :disabled="!!busy" @click="open(entry)"><div class="thumbnail" :class="fileVisualClass(entry.name,entry.folder?'folder':fileKind(entry.name))"><component :is="fileIcon(entry.name,entry.folder?'folder':fileKind(entry.name))" :size="48"/></div><div class="file-card-copy"><strong>{{entry.name}}</strong><span>{{entry.folder?t('Folder'):formatSize(entry.size)}}</span></div></button><button v-if="!entry.folder||!canSaveFolder" class="icon-button" :disabled="!!busy" :aria-label="entry.folder?t('Download ZIP'):t('Download {0}',entry.name)" @click="download(entry)"><Download :size="18"/></button></article><p v-if="!entries.length">{{t("This folder is empty.")}}</p></div>
  <div v-if="rootFile" class="modal-footer"><button class="secondary-button" :disabled="!!busy" @click="open(rootFile)">{{t("Open file")}}</button><button class="primary-button" :disabled="!!busy" @click="download(rootFile)"><Download :size="17"/>{{t("Download")}} · {{formatSize(rootFile.size)}}</button></div>
  <Teleport to="body"><div v-if="preview" class="modal-backdrop preview-backdrop shared-preview-backdrop" @click.self="releasePreview"><section class="modal-card preview-modal" role="dialog" aria-modal="true" :aria-label="preview.name"><header class="preview-header"><strong>{{preview.name}}</strong><button class="preview-close" :aria-label="t('Close preview')" @click="releasePreview"><X :size="23"/></button></header><div class="preview-stage"><video v-if="preview.kind==='video'" ref="media" class="preview-video" controls playsinline autoplay/><div v-else-if="preview.kind==='audio'" class="preview-audio"><audio ref="media" :src="preview.url||undefined" controls autoplay/></div><iframe v-else-if="preview.kind==='pdf'" class="preview-pdf" :src="preview.url" :title="preview.name"/><div v-else-if="preview.kind==='file'" class="preview-placeholder"><h3>{{preview.name}}</h3><p>{{t("This file type does not have a browser preview. You can download it to open it in another app.")}}</p><button class="secondary-button" :disabled="!!busy" @click="downloadPreview"><Download :size="17"/>{{t("Download")}}</button></div><img v-else class="preview-image" :src="preview.url" :alt="preview.name"/><button v-if="previewFiles.length>1" class="preview-nav preview-previous" :disabled="!!busy" :aria-label="t('Previous file')" @click="navigatePreview(-1)"><ArrowLeft :size="24"/></button><button v-if="previewFiles.length>1" class="preview-nav preview-next" :disabled="!!busy" :aria-label="t('Next file')" @click="navigatePreview(1)"><ArrowRight :size="24"/></button></div><footer class="preview-footer">{{t("← → to browse · Esc to close")}}</footer></section></div></Teleport>
 </div>
</template>
