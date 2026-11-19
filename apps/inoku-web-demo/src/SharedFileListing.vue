<script setup lang="ts" generic="E extends {name:string;path:string;folder:boolean;size:number;version?:string}">
import { computed, onBeforeUnmount, onMounted, ref, watch } from "vue";
import { Download, Ellipsis, Play, Grid2X2, LayoutList, ArrowUpNarrowWide, ArrowDownWideNarrow } from "lucide-vue-next";
import { fileBadge, fileKind, fileVisualClass, formatSize, type Kind } from "./fileVisuals";
import FileGridCard from "./FileGridCard.vue";
import SharedFileThumbnail from "./SharedFileThumbnail.vue";
import FilePagination from "./FilePagination.vue";
import { t } from "./i18n";
const props=defineProps<{ entries: E[]; loadImage: (entry: E, signal: AbortSignal) => Promise<string>; imageUrl: (entry: E) => string; disabled?: boolean }>();
const emit=defineEmits<{open:[entry:E];download:[entry:E];order:[entries:E[]]}>();
const view=ref<'grid'|'list'>('grid'),sort=ref('Name'),ascending=ref(true),page=ref(1),pageSize=ref(25);
const listing=ref<HTMLElement|null>(null),menuPath=ref<string|null>(null);
const kindOf=(entry:E):Kind=>entry.folder?'folder':fileKind(entry.name);
function modified(entry:E){
 const time=Number(entry.version?.split(':')[1])/1e6;
 return Number.isFinite(time)&&time>0?new Date(time).toLocaleDateString():'';
}
function detail(entry:E){return entry.folder?t('Folder'):[formatSize(entry.size),modified(entry)].filter(Boolean).join(' · ')}
function openEntry(entry:E){if(!props.disabled){menuPath.value=null;emit('open',entry)}}
function toggleMenu(entry:E){if(!props.disabled)menuPath.value=menuPath.value===entry.path?null:entry.path}
function showMenu(entry:E){if(!props.disabled)menuPath.value=entry.path}
function outsideClick(event:MouseEvent){
 if(!(event.target instanceof Element)||!listing.value?.contains(event.target)||!event.target.closest('.card-menu,.row-more,.item-action-menu'))menuPath.value=null;
}
const sorted=computed(()=>[...props.entries].sort((a,b)=>{
 if(a.folder!==b.folder)return Number(b.folder)-Number(a.folder);
 const delta=sort.value==='Size'?a.size-b.size:sort.value==='Type'?fileKind(a.name).localeCompare(fileKind(b.name)):0;
 return (delta||a.name.localeCompare(b.name,undefined,{numeric:true}))*(ascending.value?1:-1);
}));
const visible=computed(()=>sorted.value.slice((page.value-1)*pageSize.value,page.value*pageSize.value));
watch([()=>props.entries,sort,ascending,pageSize],()=>{page.value=1},{flush:'sync'});
watch(sorted,entries=>emit('order',entries),{immediate:true});
watch([visible,view,()=>props.disabled],()=>{menuPath.value=null});
onMounted(()=>document.addEventListener('click',outsideClick));
onBeforeUnmount(()=>document.removeEventListener('click',outsideClick));
</script>
<template>
 <div ref="listing" class="shared-file-listing" @keydown.esc.stop="menuPath=null">
 <div class="shared-listing-controls"><span>{{t('{0} items',entries.length)}}</span><label class="shared-sort-control"><span>{{t('Sorted by')}}</span><select v-model="sort" :aria-label="t('Sort files')"><option value="Name">{{t('Name')}}</option><option value="Size">{{t('Size')}}</option><option value="Type">{{t('Type')}}</option></select></label><button class="icon-button" :aria-label="ascending?t('Sort descending'):t('Sort ascending')" @click="ascending=!ascending"><ArrowDownWideNarrow v-if="ascending" :size="18"/><ArrowUpNarrowWide v-else :size="18"/></button><button class="icon-button" :aria-label="t('Grid view')" :aria-pressed="view==='grid'" @click="view='grid'"><Grid2X2 :size="18"/></button><button class="icon-button" :aria-label="t('List view')" :aria-pressed="view==='list'" @click="view='list'"><LayoutList :size="18"/></button></div>
 <div v-if="view==='grid'" class="file-grid shared-listing-grid">
  <FileGridCard v-for="entry in visible" :key="entry.path" :name="entry.name" :kind="kindOf(entry)" :detail="detail(entry)" :disabled="disabled"
   @click="openEntry(entry)" @keydown.enter.self.prevent="openEntry(entry)" @contextmenu.prevent.stop="showMenu(entry)" @menu="toggleMenu(entry)">
   <template #thumbnail><SharedFileThumbnail :name="entry.name" :kind="kindOf(entry)" :src="imageUrl(entry)" :load="signal=>loadImage(entry,signal)"/></template>
   <template #menu><div v-if="menuPath===entry.path" class="item-action-menu card-action-menu" role="menu" @dblclick.stop @click.stop="menuPath=null"><button role="menuitem" :disabled="disabled" @click="emit('download',entry)"><Download :size="16"/>{{t('Download')}}</button></div></template>
  </FileGridCard>
 </div>
 <div v-else class="file-list">
  <div class="file-list-head"><span>{{t('Name')}}</span><span>{{t('Modified')}}</span><span>{{t('Size')}}</span><span></span></div>
  <div v-for="entry in visible" :key="entry.path" class="file-row file-row-functional" @contextmenu.prevent.stop="showMenu(entry)">
   <button class="row-main-button" :disabled="disabled" @click="openEntry(entry)">
    <span class="row-name"><span class="row-icon" :class="fileVisualClass(entry.name,kindOf(entry))" :data-file-badge="fileBadge(entry.name,kindOf(entry))"><SharedFileThumbnail :name="entry.name" :kind="kindOf(entry)" :src="imageUrl(entry)" :icon-size="28" :load="signal=>loadImage(entry,signal)"/><span v-if="['video','audio'].includes(kindOf(entry))" class="media-cover-play compact"><Play :size="10" fill="currentColor"/></span></span><strong>{{entry.name}}</strong></span>
    <span>{{modified(entry)||'—'}}</span><span>{{entry.folder?t('Folder'):formatSize(entry.size)}}</span><span class="row-status"></span>
   </button>
   <button class="icon-button row-more" :disabled="disabled" :aria-label="t('More actions for {0}',entry.name)" @click.stop="toggleMenu(entry)"><Ellipsis :size="18"/></button>
   <div v-if="menuPath===entry.path" class="item-action-menu list-menu" role="menu" @dblclick.stop @click.stop="menuPath=null"><button role="menuitem" :disabled="disabled" @click="emit('download',entry)"><Download :size="16"/>{{t('Download')}}</button></div>
  </div>
 </div>
 <FilePagination v-if="entries.length" :page="page" :page-size="pageSize" :total="entries.length" @page="page=$event" @page-size="pageSize=$event"/>
 </div>
</template>
<style scoped>
.shared-listing-controls {display:flex;align-items:center;justify-content:flex-end;gap:8px;margin-top:16px;}
.shared-listing-controls>span {margin-right:auto;color:var(--muted);}
.shared-sort-control {display:flex;align-items:center;gap:8px;color:var(--muted);}
.shared-listing-controls .icon-button[aria-pressed="true"] {background:transparent;color:var(--ink);box-shadow:inset 0 0 0 1px var(--moss);}
.shared-listing-controls select {background:var(--surface);border:1px solid var(--line);border-radius:8px;color:var(--ink);padding:8px;}
.shared-listing-grid {margin-top:20px;}
</style>
