<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from "vue";
import { ArrowLeft, ArrowRight, Download, Play, RefreshCw, X } from "lucide-vue-next";
import { runPublic, sharePasswordDigest, viewerToken } from "./leitherClient";
import { fileBadge, fileIcon, fileKind, fileVisualClass, formatSize } from "./fileVisuals";
import { t } from "./i18n";
type Entry={name:string;path:string;folder:boolean;size:number};
const props=defineProps<{token:string;password:string;name:string;url:string}>();
const entries=ref<Entry[]>([]),path=ref("/"),loading=ref(false),error=ref(""),preview=ref<Entry|null>(null);
const lifetime=new AbortController();let run=0;
const files=computed(()=>entries.value.filter(entry=>!entry.folder));
const index=computed(()=>files.value.findIndex(entry=>entry.path===preview.value?.path));
const kind=computed(()=>preview.value?fileKind(preview.value.name):"file");
const parent=computed(()=>path.value.slice(0,path.value.lastIndexOf("/"))||"/");
function url(entry:Entry){return props.url.replace(/\/$/,"")+entry.path.split("/").map(encodeURIComponent).join("/")}
async function browse(next:string){
 const current=++run;loading.value=true;error.value="";preview.value=null;
 try{
  const result=await runPublic<{entries:Entry[]}>("network_share",{op:"snapshot_browse",token:props.token,viewer:viewerToken(),password_hash:props.password?sharePasswordDigest(props.token,props.password):"",path:next},[],lifetime.signal);
  if(current!==run)return;
  entries.value=result.entries.sort((a,b)=>Number(b.folder)-Number(a.folder)||a.name.localeCompare(b.name,undefined,{numeric:true}));path.value=next;
 }catch(e){if(!lifetime.signal.aborted&&current===run)error.value=t("LifeDrive could not open this share link.")}
 finally{if(current===run)loading.value=false}
}
function open(entry:Entry){if(entry.folder)void browse(entry.path);else preview.value=entry}
function navigate(direction:number){if(files.value.length)preview.value=files.value[(index.value+direction+files.value.length)%files.value.length]}
function keydown(event:KeyboardEvent){
 if(!preview.value||event.altKey||event.ctrlKey||event.metaKey)return;
 const target=event.target as HTMLElement;
 if(target.closest("input,textarea,select,video,audio"))return;
 if(event.key==="Escape"){event.preventDefault();preview.value=null}
 if(event.key==="ArrowLeft"||event.key==="ArrowRight"){event.preventDefault();navigate(event.key==="ArrowLeft"?-1:1)}
}
onMounted(()=>{void browse("/");window.addEventListener("keydown",keydown)});
onBeforeUnmount(()=>{lifetime.abort();window.removeEventListener("keydown",keydown)});
</script>
<template>
 <div class="shared-folder-browser">
  <div class="live-share-toolbar"><button class="secondary-button" :disabled="path==='/'||loading" @click="browse(parent)"><ArrowLeft :size="16"/>{{t("Back")}}</button><strong>{{path==='/'?name:path.split('/').filter(Boolean).join(' / ')}}</strong><button class="icon-button" :disabled="loading" :aria-label="t('Refresh')" @click="browse(path)"><RefreshCw :size="17"/></button></div>
  <p v-if="loading" role="status">{{t("Loading…")}}</p><p v-if="error" role="alert" class="capacity-error">{{error}} <button class="text-button" @click="browse(path)">{{t("Refresh")}}</button></p>
  <div v-if="!loading&&!error" class="file-grid shared-file-grid">
   <button v-for="entry in entries" :key="entry.path" class="file-card shared-file-card" @click="open(entry)">
    <div class="thumbnail" :class="fileVisualClass(entry.name,entry.folder?'folder':fileKind(entry.name))" :data-file-badge="fileBadge(entry.name,entry.folder?'folder':fileKind(entry.name))">
     <img v-if="!entry.folder&&fileKind(entry.name)==='image'" class="content-thumbnail" :src="url(entry)" :alt="entry.name" loading="lazy"/>
     <video v-else-if="!entry.folder&&fileKind(entry.name)==='video'" :src="url(entry)+'#t=0.1'" preload="metadata" muted playsinline tabindex="-1"/>
     <component v-else :is="fileIcon(entry.name,entry.folder?'folder':fileKind(entry.name))" :size="48"/>
     <span v-if="!entry.folder&&['video','audio'].includes(fileKind(entry.name))" class="media-cover-play"><Play :size="21" fill="currentColor"/></span>
    </div><div class="file-card-copy"><strong>{{entry.name}}</strong><span>{{entry.folder?t('Folder'):formatSize(entry.size)}}</span></div>
   </button>
  </div><p v-if="!loading&&!error&&!entries.length">{{t("This folder is empty.")}}</p>
  <Teleport to="body"><div v-if="preview" class="modal-backdrop preview-backdrop shared-preview-backdrop" @click.self="preview=null"><section class="modal-card preview-modal" role="dialog" aria-modal="true" :aria-label="preview.name" @keydown.esc="preview=null">
   <header class="preview-header"><strong>{{preview.name}}</strong><div class="preview-header-actions"><a class="preview-action" :href="url(preview)" download target="_blank" rel="noopener"><Download :size="18"/>{{t("Download")}}</a><button autofocus class="preview-close" :aria-label="t('Close preview')" @click="preview=null"><X :size="23"/></button></div></header>
   <div class="preview-stage" :key="preview.path"><img v-if="kind==='image'" class="preview-image" :src="url(preview)" :alt="preview.name"/><video v-else-if="kind==='video'" class="preview-video" :src="url(preview)" controls autoplay playsinline/><div v-else-if="kind==='audio'" class="preview-audio"><h2>{{preview.name}}</h2><audio :src="url(preview)" controls autoplay/></div><iframe v-else-if="kind==='pdf'" class="preview-pdf" :src="url(preview)" :title="preview.name"/><div v-else class="preview-placeholder"><h3>{{preview.name}}</h3><p>{{t("This file type does not have a browser preview. You can download it to open it in another app.")}}</p></div>
    <button v-if="files.length>1" class="preview-nav preview-previous" :aria-label="t('Previous file')" @click="navigate(-1)"><ArrowLeft :size="24"/></button><button v-if="files.length>1" class="preview-nav preview-next" :aria-label="t('Next file')" @click="navigate(1)"><ArrowRight :size="24"/></button>
   </div><footer class="preview-footer"><span>{{t("{0} of {1} in {2}",index+1,files.length,path==='/'?name:path.split('/').at(-1))}}</span><span>{{t("← → to browse · Esc to close")}}</span></footer>
  </section></div></Teleport>
 </div>
</template>
