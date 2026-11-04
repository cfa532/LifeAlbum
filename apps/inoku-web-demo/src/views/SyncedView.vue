<script lang="ts">
// A view of the app, fetched when it is first shown. Its markup uses the app's own state, which
// App.vue provides as one object: the setup result is unwrapped like <script setup> bindings, so
// the template reads and writes the same refs and calls the same functions as before.
import { computed, inject, onBeforeUnmount, onMounted, proxyRefs, ref, watch } from "vue";
import { originalDate, modifiedDate } from "../fileDates";
import type { RemoteObject } from "../leitherClient";
import FilePagination from "../FilePagination.vue";
import { Trash2, ArchiveRestore, RefreshCw, Ellipsis, ChevronRight, Grid2X2, LayoutList, Play, Download, Copy, Check, SlidersHorizontal, ArrowUpNarrowWide, ArrowDownWideNarrow } from "lucide-vue-next";
export default {
  components: { FilePagination, Trash2, ArchiveRestore, RefreshCw, Ellipsis, ChevronRight, Grid2X2, LayoutList, Play, Download, Copy, Check, SlidersHorizontal, ArrowUpNarrowWide, ArrowDownWideNarrow },
  setup(){
    const bindings=inject<Record<string, any>>("lifedrive-app")!,app=proxyRefs(bindings);
    const selecting=ref(false),selectedPaths=ref(new Set<string>()),batchBusy=ref(false);
    const order=bindings.syncedSortBy,ascending=bindings.syncedSortAscending;
    const page=ref(1),pageSize=ref(50);
    function compare(a:RemoteObject,b:RemoteObject,key:string,direction:number){
      const value=key==="Name"?a.display_name.localeCompare(b.display_name):key==="Size"?Number(a.plaintext_size||0)-Number(b.plaintext_size||0):key==="Type"?app.remoteMediaKind(a).localeCompare(app.remoteMediaKind(b)):key==="Original date"?originalDate(a)-originalDate(b):modifiedDate(a)-modifiedDate(b);
      return (value||a.display_name.localeCompare(b.display_name))*direction;
    }
    // Use the listed backup object for operations, retaining its real path and name.
    function archiveObject(archive:{path:string}):RemoteObject{return app.syncedFolders.find((object:RemoteObject)=>object.path===archive.path)}
    const archiveApps=computed(()=>{
      const key=order.value,direction=ascending.value?1:-1;
      return app.syncedApps.map((group:any)=>({...group,archives:[...group.archives].sort((a:any,b:any)=>{
        const value=key==="Size"?a.size-b.size:key==="Recently modified"?new Date(a.modifiedAt||0).getTime()-new Date(b.modifiedAt||0).getTime():key==="Original date"?originalDate(archiveObject(a)||{})-originalDate(archiveObject(b)||{}):0;
        return (value||app.syncedDeviceName(a.deviceRoot).localeCompare(app.syncedDeviceName(b.deviceRoot)))*direction;
      })}));
    });
    const objects=computed<RemoteObject[]>(()=>{
      const key=order.value,direction=ascending.value?1:-1;
      return app.syncedPath?[...app.syncedObjects].sort((a,b)=>compare(a,b,key,direction)):archiveApps.value.flatMap((group:any)=>group.archives.map(archiveObject)).filter(Boolean);
    });
    const pagedObjects=computed(()=>objects.value.slice((page.value-1)*pageSize.value,page.value*pageSize.value));
    const visibleObjects=computed(()=>app.syncedPath?pagedObjects.value:objects.value);
    const chosen=computed(()=>objects.value.filter(object=>selectedPaths.value.has(object.path)));
    const allSelected=computed(()=>visibleObjects.value.length>0&&visibleObjects.value.every(object=>selectedPaths.value.has(object.path)));
    function clear(){selecting.value=false;selectedPaths.value=new Set();app.menuId=null}
    function toggle(object:RemoteObject,key=object.path){if(batchBusy.value)return;const next=new Set(selectedPaths.value);next.has(key)?next.delete(key):next.add(key);selectedPaths.value=next}
    function activate(object:RemoteObject){if(batchBusy.value)return;if(selecting.value)toggle(object);else void app.openBackupObject(object)}
    async function batch(action:"download"|"copy"|"trash"){
      if(batchBusy.value||app.syncedBusy)return;
      const snapshot=[...chosen.value];if(!snapshot.length)return;
      if(action==="copy"){app.copyEntries(snapshot.map(object=>({source:"backups",object:{...object}})));clear();return}
      if(action==="trash"&&!confirm(app.t("Move selected items to Backup trash?")))return;
      batchBusy.value=true;
      let completed=0;
      try{
        for(const object of snapshot){
          try{
            const succeeded=action==="download"?await app.downloadBackup(object):action==="copy"?await app.copyBackup(object):await app.trashBackup(object,true);
            if(succeeded)completed++;
          }catch{/* Continue with the remaining selected backups. */}
        }
        const message=action==="download"?app.t("{0} of {1} downloads started.",completed,snapshot.length):action==="copy"?app.t("{0} of {1} item{2} copied.",completed,snapshot.length,snapshot.length===1?"":"s"):app.t("{0} of {1} item{2} moved to Trash.",completed,snapshot.length,snapshot.length===1?"":"s");
        app.notify(message,6500);
      }finally{batchBusy.value=false;clear()}
    }
    // Backup trash: selected by trash path, which stays unique when one original path was trashed twice.
    const trashKey=(object:RemoteObject)=>object.trash_path||object.path;
    const trashChosen=computed<RemoteObject[]>(()=>app.backupTrash.filter((object:RemoteObject)=>selectedPaths.value.has(trashKey(object))));
    const allTrashSelected=computed(()=>app.backupTrash.length>0&&trashChosen.value.length===app.backupTrash.length);
    function selectAllTrash(){selectedPaths.value=allTrashSelected.value?new Set():new Set(app.backupTrash.map(trashKey))}
    async function trashBatch(action:"restore"|"purge"){
      if(batchBusy.value||app.syncedBusy)return;
      const snapshot=[...trashChosen.value];if(!snapshot.length)return;
      if(action==="purge"&&!confirm(app.t("These items will be permanently deleted. This cannot be undone.")))return;
      batchBusy.value=true;
      let completed=0;
      try{
        for(const object of snapshot){
          try{if(action==="restore"?await app.restoreBackup(object):await app.purgeBackup(object,true))completed++}
          catch{/* Continue with the remaining selected items. */}
        }
        app.notify(action==="restore"?app.t("{0} of {1} items restored.",completed,snapshot.length):app.t("{0} of {1} items permanently deleted.",completed,snapshot.length),6500);
      }finally{batchBusy.value=false;clear()}
    }
    function copyShortcut(event:KeyboardEvent){
      if(!app.modal&&chosen.value.length&&(event.metaKey||event.ctrlKey)&&event.key.toLowerCase()==="c"&&!(event.target as HTMLElement)?.closest?.("input,textarea,select,[contenteditable=true]")&&!window.getSelection()?.toString()){
        event.preventDefault();void batch("copy");
      }
    }
    let controlTimer:ReturnType<typeof setInterval>|undefined;
    function refreshChatControl(){if(document.visibilityState==="visible")void app.refreshWeChatBackupVisibility()}
    onMounted(()=>{
      window.addEventListener("keydown",copyShortcut);
      document.addEventListener("visibilitychange",refreshChatControl);
      refreshChatControl();
      controlTimer=setInterval(refreshChatControl,15000);
    });
    onBeforeUnmount(()=>{
      window.removeEventListener("keydown",copyShortcut);
      document.removeEventListener("visibilitychange",refreshChatControl);
      if(controlTimer!==undefined)clearInterval(controlTimer);
    });
    watch(()=>[app.syncedPath,app.syncedTab],()=>{clear();page.value=1});
    watch([order,ascending,pageSize],()=>{page.value=1});
    watch(()=>objects.value.length,()=>{page.value=Math.min(page.value,Math.max(1,Math.ceil(objects.value.length/pageSize.value)))});
    return {...bindings,selecting,selectedPaths,batchBusy,order,ascending,objects,pagedObjects,archiveApps,archiveObject,page,pageSize,chosen,allSelected,clear,toggle,activate,batch,
      trashKey,trashChosen,allTrashSelected,selectAllTrash,trashBatch,
      selectAll:()=>{const next=new Set(selectedPaths.value);for(const object of visibleObjects.value)allSelected.value?next.delete(object.path):next.add(object.path);selectedPaths.value=next}};
  },
};
</script>

<template>
<section class="page inner-page">
          <div class="page-title-row synced-heading"><div><p class="eyebrow">{{ t("DEVICE BACKUPS") }}</p><h1>{{syncedTab==='trash'?t("Backup trash"):syncedPath?syncedTitle:t("Synced devices")}}</h1><p>{{ t("Copies your devices saved to this node. Turn on Auto sync on your phone to add more.") }}</p></div><div class="view-toggle view-toggle-text"><button :class="{active:syncedTab==='apps'}" :disabled="batchBusy" @click="showSyncedApps">{{ t("Backups") }}</button><button :class="{active:syncedTab==='trash'}"  :disabled="batchBusy" @click="syncedTab='trash';syncedPath='';void loadSynced()">{{ t("Backup trash") }}</button></div></div>
          <p v-if="syncedError" class="capacity-error" role="alert">{{syncedError}}</p>
            <div v-if="syncedTab==='apps'" class="browser-heading compact-browser-heading"><div class="breadcrumbs"><button :disabled="batchBusy" @click="showSyncedApps">{{ t("Synced devices") }}</button><ChevronRight v-if="syncedPath" :size="14"/><button v-if="syncedParent" :disabled="batchBusy" @click="openSynced(syncedParent)">{{ t("Up") }}</button><span class="folder-count">{{syncedPath}}</span></div><div class="browser-tools"><button class="icon-button" :disabled="syncedListing||syncedLoading||syncedBusy||batchBusy" :aria-label="t('Refresh this folder')" :title="t('Refresh')" @click="syncedPath?openSynced(syncedPath):loadSynced()"><RefreshCw :size="16" :class="{'preview-spinner':syncedListing||syncedLoading}"/></button><button class="select-mode-button" :disabled="batchBusy||syncedBusy" :class="{active:selecting}" @click="selecting?clear():selecting=true">{{selecting?t("Cancel"):t("Select")}}</button><label class="sort-control"><SlidersHorizontal :size="16"/><select v-model="order" :aria-label="t('Sort files')"><option v-for="key in ['Recently modified','Original date','Name','Size','Type']" :key="key" :value="key">{{t(key==='Original date'?'Date':key==='Recently modified'?'Modified date':key)}}</option></select></label><button class="icon-button" :aria-label="ascending?t('Sort ascending'):t('Sort descending')" @click="ascending=!ascending"><ArrowUpNarrowWide v-if="ascending" :size="16"/><ArrowDownWideNarrow v-else :size="16"/></button><span v-if="syncedPath" class="view-toggle"><button :aria-label="t(&quot;Grid view&quot;)" :class="{active:viewMode==='grid'}" @click="viewMode='grid'"><Grid2X2 :size="17"/></button><button :aria-label="t(&quot;List view&quot;)" :class="{active:viewMode==='list'}" @click="viewMode='list'"><LayoutList :size="18"/></button></span></div></div>
            <div v-if="syncedTab==='apps'&&selecting" class="selection-toolbar"><strong>{{t("{0} selected",chosen.length)}}</strong><button class="text-button" :disabled="batchBusy" @click="selectAll">{{allSelected?t("Deselect page"):t("Select page")}}</button><span></span><button :disabled="!chosen.length||batchBusy||syncedBusy" @click="batch('download')"><Download :size="16"/>{{t("Download")}}</button><button :disabled="!chosen.length||batchBusy||syncedBusy" @click="batch('copy')"><Copy :size="16"/>{{t("Copy")}}</button><button class="selection-delete" :disabled="!chosen.length||batchBusy||syncedBusy" @click="batch('trash')"><Trash2 :size="16"/>{{t("Move to Trash")}}</button></div>
          <template v-if="syncedTab==='trash'">
            <div class="page-title-row"><span></span><div class="browser-tools"><button class="icon-button" :disabled="syncedLoading||syncedBusy||batchBusy" :aria-label="t('Refresh')" :title="t('Refresh')" @click="loadSynced()"><RefreshCw :size="16" :class="{'preview-spinner':syncedLoading}"/></button><button class="select-mode-button" :disabled="batchBusy||syncedBusy||(!selecting&&!backupTrash.length)" :class="{active:selecting}" @click="selecting?clear():selecting=true">{{selecting?t("Cancel"):t("Select")}}</button><button class="danger-quiet" :disabled="syncedBusy||batchBusy||selecting||!backupTrash.length" @click="emptyBackupTrash"><Trash2 :size="17"/>{{ t("Empty backup trash") }}</button></div></div>
            <div v-if="selecting" class="selection-toolbar"><strong>{{t("{0} selected",trashChosen.length)}}</strong><button class="text-button" :disabled="batchBusy" @click="selectAllTrash">{{allTrashSelected?t("Deselect all"):t("Select all")}}</button><span></span><button :disabled="!trashChosen.length||batchBusy||syncedBusy" @click="trashBatch('restore')"><ArchiveRestore :size="16"/>{{t("Restore")}}</button><button class="selection-delete" :disabled="!trashChosen.length||batchBusy||syncedBusy" @click="trashBatch('purge')"><Trash2 :size="16"/>{{t("Delete forever")}}</button></div>
            <div class="panel trash-panel backup-trash-panel"><div class="file-list-head"><span>{{ t("Name") }}</span><span>{{ t("Size") }}</span><span></span></div><div v-for="object in backupTrash" :key="trashKey(object)" class="trash-row" :class="{selected:selectedPaths.has(trashKey(object)),selecting}" @click="selecting&&toggle(object,trashKey(object))"><span class="row-name"><button v-if="selecting" class="selection-check inline" :class="{checked:selectedPaths.has(trashKey(object))}" :aria-pressed="selectedPaths.has(trashKey(object))" :aria-label="t(selectedPaths.has(trashKey(object))?'Deselect':'Select')+' '+object.display_name" :disabled="batchBusy" @click.stop="toggle(object,trashKey(object))"><Check v-if="selectedPaths.has(trashKey(object))" :size="13"/></button><span class="row-icon" :class="fileVisualClass(object.display_name,remoteMediaKind(object),object.media_type)" :data-file-badge="fileBadge(object.display_name,remoteMediaKind(object),object.media_type)"><img v-if="syncedThumbs[trashKey(object)]" class="row-thumbnail" :src="syncedThumbs[trashKey(object)]" :alt="object.display_name" @error="delete syncedThumbs[trashKey(object)]"/><component v-else :is="fileIcon(object.display_name,remoteMediaKind(object),object.media_type)" :size="23"/><span v-if="['video','audio'].includes(remoteMediaKind(object))" class="media-cover-play compact"><Play :size="10" fill="currentColor"/></span></span><span><strong :title="object.display_name">{{object.display_name}}</strong><small :title="object.original_path||object.path">{{object.original_path||object.path}}</small></span></span><span class="trash-size"><span class="trash-meta-label">{{ t("Size") }}: </span>{{object.kind==='folder'?t("Folder"):formatSize(Number(object.plaintext_size)||0)}}</span><span class="trash-actions"><template v-if="!selecting"><button :disabled="syncedBusy||batchBusy" @click="restoreBackup(object)"><ArchiveRestore :size="16"/>{{ t("Restore") }}</button><button class="danger-text-button" :disabled="syncedBusy||batchBusy" @click="purgeBackup(object)">{{ t("Delete forever") }}</button></template></span></div><div v-if="!backupTrash.length&&!syncedLoading" class="empty-state"><h3>{{ t("Backup trash is empty") }}</h3></div></div>
          </template>
          <template v-else-if="!syncedPath">
            <div v-if="syncedLoading&&!syncedFolders.length" class="empty-state roomy-empty" role="status"><RefreshCw :size="25" class="preview-spinner"/><p>{{ t("Loading your backups…") }}</p></div>
            <div v-for="app in archiveApps" :key="app.directory" class="panel transfer-panel"><div class="panel-heading"><h2>{{app.name}}</h2><span>{{app.archives.length?t("{0} backup folder{1}", app.archives.length, app.archives.length===1?'':'s'):t("No backups listed")}}</span></div><div v-if="app.archives.length" class="file-list"><div class="file-list-head"><span>{{ t("Name") }}</span><span>{{ t("Last synced") }}</span><span>{{ t("Size") }}</span><span></span></div><div v-for="archive in app.archives" :key="archive.path" class="file-row file-row-functional" :class="{selected:selectedPaths.has(archive.path)}" @contextmenu.prevent.stop="!selecting&&!batchBusy&&(menuId=`synced:${archive.path}`)"><button class="row-main-button" :disabled="batchBusy" :aria-pressed="selecting?selectedPaths.has(archive.path):undefined" @click="selecting?toggle(archiveObject(archive)):openSyncedArchive(archive.path,app.name)"><span class="row-name"><span v-if="selecting" class="selection-check inline" :class="{checked:selectedPaths.has(archive.path)}"><Check v-if="selectedPaths.has(archive.path)" :size="13"/></span><span class="row-icon" :class="fileVisualClass(syncedDeviceName(archive.deviceRoot),'folder')" :data-file-badge="fileBadge(syncedDeviceName(archive.deviceRoot),'folder')"><component :is="fileIcon(syncedDeviceName(archive.deviceRoot),'folder')" :size="28"/></span><strong>{{syncedDeviceName(archive.deviceRoot)}}</strong><small v-if="archive.legacy" class="row-note">{{ t("Earlier backup · iOS/{0}", app.name) }}</small></span><span>{{archive.modifiedAt?shortDate(archive.modifiedAt):'—'}}</span><span>{{archive.size?formatSize(archive.size):'—'}}</span><span class="row-status"></span></button><button v-if="!selecting" class="icon-button row-more" :aria-label="t(&quot;More actions for {0}&quot;, syncedDeviceName(archive.deviceRoot))" @click.stop="menuId=menuId===`synced:${archive.path}`?null:`synced:${archive.path}`"><Ellipsis :size="18"/></button><div v-if="!selecting&&menuId===`synced:${archive.path}`" class="item-action-menu" role="menu" @click.stop="menuId=null"><button :disabled="syncedBusy||batchBusy" @click="downloadBackup(archiveObject(archive))"><Download :size="16"/>{{t("Download")}}</button><button :disabled="syncedBusy||batchBusy" @click="copyBackup(archiveObject(archive))"><Copy :size="16"/>{{t("Copy")}}</button><button class="danger-menu-item" :disabled="syncedBusy||batchBusy" @click="trashBackup(archiveObject(archive))"><Trash2 :size="16"/>{{ t("Move to Trash") }}</button></div></div></div><div v-if="!app.archives.length" class="empty-state compact-empty"><p>{{ t("Turn on {0} in Auto sync on your phone to copy it here.", app.name) }}</p></div></div>
          </template>
          <template v-else>
            <FilePagination v-if="objects.length>25" :page="page" :page-size="pageSize" :total="objects.length" @page="page=$event" @page-size="pageSize=$event;page=1"/>
            <div v-if="syncedListing" class="empty-state roomy-empty" role="status"><RefreshCw :size="25" class="preview-spinner"/><p>{{ t("Loading this backup folder…") }}</p></div>
            <div v-else-if="!syncedObjects.length" class="empty-state"><h3>{{ t("This folder is empty") }}</h3></div>
            <div v-else-if="viewMode==='grid'" class="file-grid"><article v-for="object in pagedObjects" :key="object.path" class="file-card" tabindex="0"  :class="{selected:selectedPaths.has(object.path),selecting}" :aria-selected="selecting?selectedPaths.has(object.path):undefined" @click="activate(object)" @keydown.enter="activate(object)" @contextmenu.prevent="!selecting&&!batchBusy&&(menuId=`backup:${object.path}`)"><div class="thumbnail" :class="fileVisualClass(object.display_name,remoteMediaKind(object),object.media_type)" :data-file-badge="fileBadge(object.display_name,remoteMediaKind(object),object.media_type)"><button v-if="selecting" class="selection-check" :class="{checked:selectedPaths.has(object.path)}" :aria-label="t(selectedPaths.has(object.path)?'Deselect':'Select')+' '+object.display_name" :disabled="batchBusy" @click.stop="toggle(object)"><Check v-if="selectedPaths.has(object.path)" :size="15"/></button><img v-if="syncedThumbs[object.path]" class="content-thumbnail" :src="syncedThumbs[object.path]" :alt="object.display_name" @error="delete syncedThumbs[object.path]"/><component v-else :is="fileIcon(object.display_name,remoteMediaKind(object),object.media_type)" :size="48"/><span v-if="['video','audio'].includes(remoteMediaKind(object))" class="media-cover-play"><Play :size="21" fill="currentColor"/></span><button v-if="!selecting" class="card-menu visible" :aria-label="t(&quot;More actions for {0}&quot;, object.display_name)" @click.stop="menuId=menuId===`backup:${object.path}`?null:`backup:${object.path}`"><Ellipsis :size="18"/></button></div><div v-if="!selecting&&menuId===`backup:${object.path}`" class="item-action-menu card-action-menu" role="menu" @click.stop="menuId=null"><button :disabled="syncedBusy||batchBusy" @click="downloadBackup(object)"><Download :size="16"/>{{ t("Download") }}</button><button :disabled="syncedBusy||batchBusy" @click="copyBackup(object)"><Copy :size="16"/>{{ t("Copy") }}</button><button class="danger-menu-item" :disabled="syncedBusy||batchBusy" @click="trashBackup(object)"><Trash2 :size="16"/>{{ t("Move to Trash") }}</button></div><div class="file-card-copy"><strong>{{object.display_name}}</strong><span>{{object.kind==='folder'?t("Folder"):formatSize(Number(object.plaintext_size)||0)}}</span></div></article></div>
            <div v-else class="file-list"><div class="file-list-head"><span>{{ t("Name") }}</span><span>{{ t("Modified") }}</span><span>{{ t("Size") }}</span><span></span></div><div v-for="object in pagedObjects" :key="object.path" class="file-row file-row-functional" :class="{selected:selectedPaths.has(object.path)}" @contextmenu.prevent="!selecting&&!batchBusy&&(menuId=`backup:${object.path}`)"><button class="row-main-button" :aria-pressed="selecting?selectedPaths.has(object.path):undefined" @click="activate(object)"><span class="row-name"><span v-if="selecting" class="selection-check inline" :class="{checked:selectedPaths.has(object.path)}"><Check v-if="selectedPaths.has(object.path)" :size="13"/></span><span class="row-icon" :class="fileVisualClass(object.display_name,remoteMediaKind(object),object.media_type)" :data-file-badge="fileBadge(object.display_name,remoteMediaKind(object),object.media_type)"><img v-if="syncedThumbs[object.path]" class="row-thumbnail" :src="syncedThumbs[object.path]" :alt="object.display_name" @error="delete syncedThumbs[object.path]"/><component v-else :is="fileIcon(object.display_name,remoteMediaKind(object),object.media_type)" :size="28"/><span v-if="['video','audio'].includes(remoteMediaKind(object))" class="media-cover-play compact"><Play :size="10" fill="currentColor"/></span></span><strong>{{object.display_name}}</strong></span><span>{{object.modified_at?new Date(object.modified_at).toLocaleDateString(language):'—'}}</span><span>{{object.kind==='folder'?t("Folder"):formatSize(Number(object.plaintext_size)||0)}}</span><span class="row-status"></span></button><button v-if="!selecting" class="icon-button row-more" :aria-label="t(&quot;More actions for {0}&quot;, object.display_name)" @click.stop="menuId=menuId===`backup:${object.path}`?null:`backup:${object.path}`"><Ellipsis :size="18"/></button><div v-if="!selecting&&menuId===`backup:${object.path}`" class="item-action-menu" role="menu" @click.stop="menuId=null"><button :disabled="syncedBusy||batchBusy" @click="downloadBackup(object)"><Download :size="16"/>{{ t("Download") }}</button><button :disabled="syncedBusy||batchBusy" @click="copyBackup(object)"><Copy :size="16"/>{{ t("Copy") }}</button><button class="danger-menu-item" :disabled="syncedBusy||batchBusy" @click="trashBackup(object)"><Trash2 :size="16"/>{{ t("Move to Trash") }}</button></div></div></div>
            <FilePagination v-if="objects.length>25" :page="page" :page-size="pageSize" :total="objects.length" @page="page=$event" @page-size="pageSize=$event;page=1"/>
          </template>
        </section>
</template>
