<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from "vue";
import { ArrowLeft, ArrowRight, Download, RefreshCw, X } from "lucide-vue-next";
import { runPublic, sharePasswordDigest, viewerToken } from "./leitherClient";
import { isPublicShareGateway, nodeUrl, shareDownloadOrigin, startSharedDownload } from "./leitherRuntime";
import { fileKind, unsupportedBrowserVideo } from "./fileVisuals";
import { t } from "./i18n";
import SharedFileListing from "./SharedFileListing.vue";
import { useSharedImages } from "./sharedImageCache";
import { sharedImagePreview } from "./sharedImagePreview";
import VideoLoadingSpinner from "./VideoLoadingSpinner.vue";
import MediaDownloadProgress from "./MediaDownloadProgress.vue";
import ZoomableImage from "./ZoomableImage.vue";
import { mediaResponseBlob } from "./mediaDownload";
import { onSharedFolderPop, pushSharedFolder, sharedFolderPath } from "./sharedFolderHistory";
type Entry={name:string;path:string;folder:boolean;size:number};
const props=defineProps<{token:string;password:string;name:string;url:string}>();
const entries=ref<Entry[]>([]),path=ref("/"),loading=ref(false),error=ref(""),preview=ref<Entry|null>(null);
const videoWaiting=ref(false);
const previewUrl=ref(""),previewLoading=ref(false),previewError=ref(""),orderedEntries=ref<Entry[]>([]);
const images=useSharedImages<Entry>(async(entry,signal,progress)=>{
 if(entry.size>128*1024*1024)throw new Error("Image too large");
 const response=await fetch(url(entry),{signal,credentials:"omit"});
 if(!response.ok)throw new Error("Shared image unavailable");
 const blob=await mediaResponseBlob(response,entry.size,progress);
 if(blob.size!==entry.size)throw new Error("Shared image incomplete");
 return blob;
},sharedImagePreview(props.token,props.password));
const imageUrl=(entry:Entry)=>images.urls.value[images.key(entry)]??"";
const loadImage=(entry:Entry,signal:AbortSignal)=>images.get(entry,false,signal);
const lifetime=new AbortController();let run=0,previewRun=0,stopFolderHistory:(()=>void)|undefined;
const files=computed(()=>orderedEntries.value.filter(entry=>!entry.folder));
const index=computed(()=>files.value.findIndex(entry=>entry.path===preview.value?.path));
const kind=computed(()=>preview.value?fileKind(preview.value.name):"file");
const downloadProgress=computed(()=>preview.value?images.downloads.value[images.key(preview.value)]:undefined);
function url(entry:Entry){return props.url.replace(/\/$/,"")+entry.path.split("/").map(encodeURIComponent).join("/")}
// push records a folder opened from the list (sharedFolderHistory.ts); Back and Forward
// arrive through popstate and only show the folder their entry holds.
async function browse(next:string,push=false){
 const current=++run;loading.value=true;error.value="";closePreview();
 try{
  const result=await runPublic<{entries:Entry[]}>("network_share",{op:"snapshot_browse",token:props.token,viewer:viewerToken(),password_hash:props.password?sharePasswordDigest(props.token,props.password):"",path:next},[],lifetime.signal);
  if(current!==run)return;
  entries.value=result.entries.sort((a,b)=>Number(b.folder)-Number(a.folder)||a.name.localeCompare(b.name,undefined,{numeric:true}));path.value=next;if(push)pushSharedFolder(next);
 }catch(e){if(!lifetime.signal.aborted&&current===run)error.value=t("LifeDrive could not open this share link.")}
 finally{if(current===run)loading.value=false}
}
function closePreview(){previewRun++;videoWaiting.value=false;preview.value=null;previewUrl.value="";previewError.value="";previewLoading.value=false}
async function open(entry:Entry){
 if(entry.folder){void browse(entry.path,true);return}
 closePreview();preview.value=entry;
 if(unsupportedBrowserVideo(entry.name)){
  previewError.value=t("This browser cannot play this media format. Download it instead.");
  return;
 }
 videoWaiting.value=fileKind(entry.name)==="video";previewUrl.value=imageUrl(entry);previewLoading.value=true;
 const current=previewRun;
 try{
  const result=fileKind(entry.name)==="image"?await images.get(entry,true):url(entry);
  if(current===previewRun)previewUrl.value=result;
 }catch{if(current===previewRun)previewError.value=t("This file could not be opened from LifeDrive.")}
 finally{if(current===previewRun)previewLoading.value=false}
}
// A download comes from the sender's node itself, on its Leither port, and is
// saved from the node's own page so it keeps its name (sharedDownload.ts). On
// the HTTPS gateway the node's direct address is looked up first; previews
// there stay on the gateway's origin.
async function download(entry:Entry){
 const base=nodeUrl().replace(/\/$/,""),address=url(entry);
 try{
  const origin=isPublicShareGateway()?await shareDownloadOrigin(lifetime.signal):base;
  if(!origin||!address.startsWith(base+"/mm/"))throw new Error("lifedrive.share.node_unreachable");
  startSharedDownload(origin,{path:address.slice(base.length),name:entry.name});
 }catch(e){if(!lifetime.signal.aborted){closePreview();error.value=t("No public download address is available.")}}
}
function navigate(direction:number){if(files.value.length)void open(files.value[(index.value+direction+files.value.length)%files.value.length]!)}
function keydown(event:KeyboardEvent){
 if(!preview.value||event.altKey||event.ctrlKey||event.metaKey)return;
 const target=event.target as HTMLElement;
 if(target.closest("input,textarea,select,video,audio"))return;
 if(event.key==="Escape"){event.preventDefault();closePreview()}
 if(event.key==="ArrowLeft"||event.key==="ArrowRight"){event.preventDefault();navigate(event.key==="ArrowLeft"?-1:1)}
}
// The page's Back is the browser's Back, so the two never disagree about the folder shown.
function up(){history.back()}
onMounted(()=>{void browse(sharedFolderPath());stopFolderHistory=onSharedFolderPop(next=>void browse(next));window.addEventListener("keydown",keydown)});
onBeforeUnmount(()=>{lifetime.abort();stopFolderHistory?.();window.removeEventListener("keydown",keydown)});
</script>
<template>
 <div class="shared-folder-browser">
  <div class="live-share-toolbar"><button class="secondary-button" :disabled="path==='/'||loading" @click="up"><ArrowLeft :size="16"/>{{t("Back")}}</button><strong>{{path==='/'?name:path.split('/').filter(Boolean).join(' / ')}}</strong><button class="icon-button" :disabled="loading" :aria-label="t('Refresh')" @click="browse(path)"><RefreshCw :size="17"/></button></div>
  <p v-if="loading" role="status">{{t("Loading…")}}</p><p v-if="error" role="alert" class="capacity-error">{{error}} <button class="text-button" @click="browse(path)">{{t("Refresh")}}</button></p>
  <SharedFileListing v-if="!loading&&!error" :entries="entries" :load-image="loadImage" :image-url="imageUrl" @open="open" @download="download" @order="orderedEntries=$event"/>
  <p v-if="!loading&&!error&&!entries.length">{{t("This folder is empty.")}}</p>
  <Teleport to="body"><div v-if="preview" class="modal-backdrop preview-backdrop shared-preview-backdrop" @click.self="closePreview"><section class="preview-modal" role="dialog" aria-modal="true" :aria-label="preview.name" @keydown.esc="closePreview">
   <header class="preview-header"><strong>{{preview.name}}</strong><div class="preview-header-actions"><button class="preview-action" @click="download(preview)"><Download :size="18"/>{{t("Download")}}</button><button autofocus class="preview-close" :aria-label="t('Close preview')" @click="closePreview"><X :size="23"/></button></div></header>
   <div class="preview-stage" :key="preview.path"><div v-if="previewError" class="preview-placeholder"><h3>{{preview.name}}</h3><p>{{previewError}}</p></div><div v-else-if="previewLoading&&!previewUrl" class="preview-placeholder"><template v-if="downloadProgress === undefined && kind !== 'video'"><RefreshCw class="preview-spinner" :size="32"/><strong>{{t("Opening preview…")}}</strong></template></div><ZoomableImage v-else-if="kind==='image'" class="preview-image" :src="previewUrl" :alt="preview.name"/><video v-else-if="kind==='video'" class="preview-video" :src="previewUrl" controls autoplay playsinline
                @waiting="videoWaiting=true" @canplay="videoWaiting=false" @playing="videoWaiting=false"
                @error="videoWaiting=false;previewError=t('This video could not be loaded from LifeDrive.')"/><div v-else-if="kind==='audio'" class="preview-audio"><h2>{{preview.name}}</h2><audio :src="previewUrl" controls autoplay/></div><iframe v-else-if="kind==='pdf'" class="preview-pdf" :src="previewUrl" :title="preview.name"/><div v-else class="preview-placeholder"><h3>{{preview.name}}</h3><p>{{t("This file type does not have a browser preview. You can download it to open it in another app.")}}</p></div>
    <VideoLoadingSpinner v-if="kind==='video' && videoWaiting && !previewUrl && !previewError"/>
    <MediaDownloadProgress v-if="downloadProgress !== undefined" :value="downloadProgress"/>
    <button v-if="files.length>1" class="preview-nav preview-previous" :aria-label="t('Previous file')" @click="navigate(-1)"><ArrowLeft :size="24"/></button><button v-if="files.length>1" class="preview-nav preview-next" :aria-label="t('Next file')" @click="navigate(1)"><ArrowRight :size="24"/></button>
   </div><footer class="preview-footer"><span>{{t("{0} of {1} in {2}",index+1,files.length,path==='/'?name:path.split('/').at(-1))}}</span><span>{{t("← → to browse · Esc to close")}}</span></footer>
  </section></div></Teleport>
 </div>
</template>
