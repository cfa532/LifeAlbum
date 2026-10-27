<script setup lang="ts" generic="E extends {name:string;path:string;folder:boolean;size:number;version?:string}">
import { computed, ref, watch } from "vue";
import { Download, Grid2X2, LayoutList, ArrowUpNarrowWide, ArrowDownWideNarrow } from "lucide-vue-next";
import { fileKind, fileVisualClass, formatSize } from "./fileVisuals";
import SharedFileThumbnail from "./SharedFileThumbnail.vue";
import FilePagination from "./FilePagination.vue";
import { t } from "./i18n";
const props=defineProps<{ entries: E[]; loadImage: (entry: E, signal: AbortSignal) => Promise<string>; imageUrl: (entry: E) => string; disabled?: boolean }>();
const emit=defineEmits<{open:[entry:E];download:[entry:E];order:[entries:E[]]}>();
const view=ref<'grid'|'list'>('grid'),sort=ref('Name'),ascending=ref(true),page=ref(1),pageSize=ref(25);
const sorted=computed(()=>[...props.entries].sort((a,b)=>{
 if(a.folder!==b.folder)return Number(b.folder)-Number(a.folder);
 const delta=sort.value==='Size'?a.size-b.size:sort.value==='Type'?fileKind(a.name).localeCompare(fileKind(b.name)):0;
 return (delta||a.name.localeCompare(b.name,undefined,{numeric:true}))*(ascending.value?1:-1);
}));
const visible=computed(()=>sorted.value.slice((page.value-1)*pageSize.value,page.value*pageSize.value));
watch([()=>props.entries,sort,ascending,pageSize],()=>{page.value=1},{flush:'sync'});
watch(sorted,entries=>emit('order',entries),{immediate:true});
</script>
<template>
 <div class="shared-listing-controls"><span>{{t('{0} items',entries.length)}}</span><label class="shared-sort-control"><span>{{t('Sorted by')}}</span><select v-model="sort" :aria-label="t('Sort files')"><option value="Name">{{t('Name')}}</option><option value="Size">{{t('Size')}}</option><option value="Type">{{t('Type')}}</option></select></label><button class="icon-button" :aria-label="ascending?t('Sort descending'):t('Sort ascending')" @click="ascending=!ascending"><ArrowDownWideNarrow v-if="ascending" :size="18"/><ArrowUpNarrowWide v-else :size="18"/></button><button class="icon-button" :aria-label="t('Grid view')" :aria-pressed="view==='grid'" @click="view='grid'"><Grid2X2 :size="18"/></button><button class="icon-button" :aria-label="t('List view')" :aria-pressed="view==='list'" @click="view='list'"><LayoutList :size="18"/></button></div>
 <div :class="view==='grid'?'file-grid shared-file-grid':'file-list'">
  <article v-for="entry in visible" :key="entry.path" :class="view==='grid'?'file-card shared-file-card':'file-row'">
   <button :class="view==='grid'?'shared-network-open':'row-main-button'" :disabled="disabled" @click="emit('open',entry)">
    <span :class="[view==='grid'?'thumbnail':'row-icon',fileVisualClass(entry.name,entry.folder?'folder':fileKind(entry.name))]" :data-file-kind="entry.folder?'folder':fileKind(entry.name)"><SharedFileThumbnail :name="entry.name" :kind="entry.folder?'folder':fileKind(entry.name)" :src="imageUrl(entry)" :load="signal=>loadImage(entry,signal)"/></span>
    <span class="file-card-copy"><strong>{{entry.name}}</strong><span>{{entry.folder?t('Folder'):formatSize(entry.size)}}</span></span>
   </button><button class="icon-button" :disabled="disabled" :aria-label="t('Download {0}',entry.name)" @click="emit('download',entry)"><Download :size="18"/></button>
  </article>
 </div>
 <FilePagination v-if="entries.length" :page="page" :page-size="pageSize" :total="entries.length" @page="page=$event" @page-size="pageSize=$event"/>
</template>
<style scoped>
.shared-listing-controls {display:flex;align-items:center;justify-content:flex-end;gap:8px;margin-top:16px;}
.shared-listing-controls>span {margin-right:auto;color:var(--muted);}
.shared-sort-control {display:flex;align-items:center;gap:8px;color:var(--muted);}
.shared-listing-controls .icon-button[aria-pressed="true"] {background:transparent;color:var(--ink);box-shadow:inset 0 0 0 1px var(--moss);}
.shared-listing-controls select {background:var(--surface);border:1px solid var(--line);border-radius:8px;color:var(--ink);padding:8px;}
.file-row {display:flex;align-items:center;}.row-main-button {flex:1;display:flex;gap:14px;align-items:center;text-align:left;min-width:0;}.row-icon {flex:none;position:relative;width:44px;height:44px;overflow:hidden;border-radius:8px;}
.file-card-copy {display:flex;flex-direction:column;min-width:0;}.file-card-copy strong {overflow:hidden;text-overflow:ellipsis;}
</style>
