<script lang="ts">
// A view of the app, fetched when it is first shown. Its markup uses the app's own state, which
// App.vue provides as one object: the setup result is unwrapped like <script setup> bindings, so
// the template reads and writes the same refs and calls the same functions as before.
import { computed, inject, onBeforeUnmount, onMounted, proxyRefs, ref, watch } from "vue";
import { originalDate, modifiedDate } from "../fileDates";
import type { RemoteObject } from "../leitherClient";
import FileGridCard from "../FileGridCard.vue";
import FilePagination from "../FilePagination.vue";
import FileDetailsDrawer from "../FileDetailsDrawer.vue";
import { Trash2, ArchiveRestore, RefreshCw, Ellipsis, ChevronRight, Grid2X2, LayoutList, Play, Download, Copy, Check, Info, SlidersHorizontal, ArrowUpNarrowWide, ArrowDownWideNarrow } from "lucide-vue-next";
export default {
  components: { FileGridCard, FilePagination, FileDetailsDrawer, Trash2, ArchiveRestore, RefreshCw, Ellipsis, ChevronRight, Grid2X2, LayoutList, Play, Download, Copy, Check, Info, SlidersHorizontal, ArrowUpNarrowWide, ArrowDownWideNarrow },
  setup(){
    const bindings=inject<Record<string, any>>("lifedrive-app")!,app=proxyRefs(bindings);
    const selecting=bindings.syncedSelecting,selectedPaths=bindings.syncedSelected,batchBusy=ref(false);
    const order=bindings.syncedSortBy,ascending=bindings.syncedSortAscending;
    // The page lives in App.vue, like the sort, so it is still there after a visit to another view.
    const page=bindings.syncedPage,pageSize=bindings.syncedPageSize;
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
    // Found in the listing, so the drawer closes when its item is trashed or the folder changes.
    const detailsPath=ref<string|null>(null);
    const details=computed(()=>objects.value.find(object=>object.path===detailsPath.value));
    const pagedObjects=computed(()=>objects.value.slice((page.value-1)*pageSize.value,page.value*pageSize.value));
    const visibleObjects=computed(()=>app.syncedPath?pagedObjects.value:objects.value);
    const chosen=computed(()=>objects.value.filter(object=>selectedPaths.value.has(object.path)));
    const allSelected=computed(()=>visibleObjects.value.length>0&&visibleObjects.value.every(object=>selectedPaths.value.has(object.path)));
    function clear(){selecting.value=false;selectedPaths.value=new Set();app.menuId=null}
    function toggle(object:RemoteObject,key=object.path){if(!batchBusy.value)app.toggleSyncedSelected(key)}
    function activate(object:RemoteObject){if(batchBusy.value)return;if(selecting.value&&object.kind==="folder")toggle(object);else void app.openBackupObject(object)}
    async function batch(action:"download"|"copy"|"trash"){
      if(batchBusy.value||app.syncedBusy)return;
      const snapshot=[...chosen.value];if(!snapshot.length)return;
      if(action==="copy"){app.openCopyTo(snapshot.map(object=>({source:"backups",object:{...object}})));clear();return}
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
    // The toolbar's trash button toggles the trash panel in place; leaving it returns to the device list.
    function toggleTrash(){
      if(batchBusy.value)return;
      if(app.syncedTab==="trash")app.showSyncedApps();
      else{app.syncedTab="trash";app.syncedPath="";void app.loadSynced()}
    }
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
    onMounted(()=>{
      window.addEventListener("keydown",copyShortcut);
    });
    onBeforeUnmount(()=>{
      window.removeEventListener("keydown",copyShortcut);
      app.showSyncedPage([]);
      clear();
    });
    watch(()=>[app.syncedPath,app.syncedTab],()=>{clear();detailsPath.value=null;page.value=1});
    // A page's covers are asked for while it is shown; a new page, sort or folder replaces the ask.
    watch(()=>app.syncedTab==="apps"&&app.syncedPath?pagedObjects.value:[],objects=>app.showSyncedPage(objects),{immediate:true});
    watch([order,ascending,pageSize],()=>{page.value=1});
    watch(()=>objects.value.length,()=>{page.value=Math.min(page.value,Math.max(1,Math.ceil(objects.value.length/pageSize.value)))});
    return {...bindings,detailsPath,details,selecting,selectedPaths,batchBusy,order,ascending,objects,pagedObjects,archiveApps,archiveObject,page,pageSize,chosen,allSelected,clear,toggle,activate,batch,
      trashKey,trashChosen,allTrashSelected,selectAllTrash,trashBatch,toggleTrash,
      selectAll:()=>{const next=new Set(selectedPaths.value);for(const object of visibleObjects.value)allSelected.value?next.delete(object.path):next.add(object.path);selectedPaths.value=next}};
  },
};
</script>

<template>
<section class="page inner-page">
          <div class="page-title-row synced-heading"><div><p class="eyebrow">{{ t("DEVICE BACKUPS") }}</p><h1>{{syncedPath?syncedTitle:t("Synced devices")}}</h1></div><div class="browser-tools"><button class="icon-button" :disabled="syncedLoading||syncedBusy||batchBusy||(syncedTab==='apps'&&syncedListing)" :aria-label="syncedTab==='apps'?t('Refresh this folder'):t('Refresh')" :title="t('Refresh')" @click="syncedTab==='trash'?loadSynced():(syncedPath?openSynced(syncedPath):loadSynced())"><RefreshCw :size="16" :class="{'preview-spinner':syncedListing||syncedLoading}"/></button><button class="select-mode-button" :disabled="batchBusy||syncedBusy||(syncedTab==='trash'&&!selecting&&!backupTrash.length)" :class="{active:selecting}" @click="selecting?clear():selecting=true">{{selecting?t("Cancel"):t("Select")}}</button><template v-if="syncedTab==='apps'"><label class="sort-control"><SlidersHorizontal :size="16"/><select v-model="order" :aria-label="t('Sort files')"><option v-for="key in ['Recently modified','Original date','Name','Size','Type']" :key="key" :value="key">{{t(key==='Original date'?'Date':key==='Recently modified'?'Modified date':key)}}</option></select></label><button class="icon-button" :aria-label="ascending?t('Sort ascending'):t('Sort descending')" @click="ascending=!ascending"><ArrowUpNarrowWide v-if="ascending" :size="16"/><ArrowDownWideNarrow v-else :size="16"/></button><span v-if="syncedPath" class="view-toggle"><button :aria-label="t(&quot;Grid view&quot;)" :class="{active:viewMode==='grid'}" @click="viewMode='grid'"><Grid2X2 :size="17"/></button><button :aria-label="t(&quot;List view&quot;)" :class="{active:viewMode==='list'}" @click="viewMode='list'"><LayoutList :size="18"/></button></span></template><button v-else class="danger-quiet" :disabled="syncedBusy||batchBusy||selecting||!backupTrash.length" @click="emptyBackupTrash"><Trash2 :size="17"/>{{ t("Empty backup trash") }}</button><button class="icon-button" :class="{active:syncedTab==='trash'}" :aria-pressed="syncedTab==='trash'" :aria-label="t('Backup trash')" :title="t('Backup trash')" :disabled="batchBusy" @click="toggleTrash"><Trash2 :size="17"/></button></div></div>
          <p v-if="syncedError" class="capacity-error" role="alert">{{syncedError}}</p>
            <div v-if="syncedTab==='apps'&&syncedPath" class="browser-heading compact-browser-heading"><div class="breadcrumbs"><button :disabled="batchBusy" @click="showSyncedApps">{{ t("Synced devices") }}</button><ChevronRight :size="14"/><button v-if="syncedParent" :disabled="batchBusy" @click="openSynced(syncedParent)">{{ t("Up") }}</button><span class="folder-count">{{syncedPath}}</span></div></div>
            <div v-if="syncedTab==='apps'&&selecting" class="selection-toolbar"><strong>{{t("{0} selected",chosen.length)}}</strong><button class="text-button" :disabled="batchBusy" @click="selectAll">{{allSelected?t("Deselect page"):t("Select page")}}</button><span></span><button :disabled="!chosen.length||batchBusy||syncedBusy" @click="batch('download')"><Download :size="16"/>{{t("Download")}}</button><button :disabled="!chosen.length||batchBusy||syncedBusy" @click="batch('copy')"><Copy :size="16"/>{{t("Copy to")}}</button><button class="selection-delete" :disabled="!chosen.length||batchBusy||syncedBusy" @click="batch('trash')"><Trash2 :size="16"/>{{t("Move to Trash")}}</button></div>
          <template v-if="syncedTab==='trash'">
            <div v-if="selecting" class="selection-toolbar"><strong>{{t("{0} selected",trashChosen.length)}}</strong><button class="text-button" :disabled="batchBusy" @click="selectAllTrash">{{allTrashSelected?t("Deselect all"):t("Select all")}}</button><span></span><button :disabled="!trashChosen.length||batchBusy||syncedBusy" @click="trashBatch('restore')"><ArchiveRestore :size="16"/>{{t("Restore")}}</button><button class="selection-delete" :disabled="!trashChosen.length||batchBusy||syncedBusy" @click="trashBatch('purge')"><Trash2 :size="16"/>{{t("Delete forever")}}</button></div>
            <div class="panel trash-panel backup-trash-panel"><div class="file-list-head"><span>{{ t("Name") }}</span><span>{{ t("Size") }}</span><span></span></div><div v-for="object in backupTrash" :key="trashKey(object)" class="trash-row" :class="{selected:selectedPaths.has(trashKey(object)),selecting}" @click="selecting&&toggle(object,trashKey(object))"><span class="row-name"><button v-if="selecting" class="selection-check inline" :class="{checked:selectedPaths.has(trashKey(object))}" :aria-pressed="selectedPaths.has(trashKey(object))" :aria-label="t(selectedPaths.has(trashKey(object))?'Deselect':'Select')+' '+object.display_name" :disabled="batchBusy" @click.stop="toggle(object,trashKey(object))"><Check v-if="selectedPaths.has(trashKey(object))" :size="13"/></button><span class="row-icon" :class="fileVisualClass(object.display_name,remoteMediaKind(object),object.media_type)" :data-file-badge="fileBadge(object.display_name,remoteMediaKind(object),object.media_type)"><img v-if="syncedThumbs[trashKey(object)]" class="row-thumbnail" :src="syncedThumbs[trashKey(object)]" :alt="object.display_name" @error="delete syncedThumbs[trashKey(object)]"/><component v-else :is="fileIcon(object.display_name,remoteMediaKind(object),object.media_type)" :size="23"/><span v-if="['video','audio'].includes(remoteMediaKind(object))" class="media-cover-play compact"><Play :size="10" fill="currentColor"/></span></span><span><strong :title="object.display_name">{{object.display_name}}</strong><small :title="object.original_path||object.path">{{object.original_path||object.path}}</small></span></span><span class="trash-size"><span class="trash-meta-label">{{ t("Size") }}: </span>{{object.kind==='folder'?t("Folder"):formatSize(Number(object.plaintext_size)||0)}}</span><span class="trash-actions"><template v-if="!selecting"><button :disabled="syncedBusy||batchBusy" @click="restoreBackup(object)"><ArchiveRestore :size="16"/>{{ t("Restore") }}</button><button class="danger-text-button" :disabled="syncedBusy||batchBusy" @click="purgeBackup(object)">{{ t("Delete forever") }}</button></template></span></div><div v-if="!backupTrash.length&&!syncedLoading" class="empty-state"><h3>{{ t("Backup trash is empty") }}</h3></div></div>
          </template>
          <template v-else-if="!syncedPath">
            <div v-if="syncedLoading&&!syncedFolders.length" class="empty-state roomy-empty" role="status"><RefreshCw :size="25" class="preview-spinner"/><p>{{ t("Loading your backups…") }}</p></div>
            <div v-for="app in archiveApps" :key="app.directory" class="panel transfer-panel"><div class="panel-heading"><h2>{{app.name}}</h2><span>{{app.archives.length?t("{0} backup folder{1}", app.archives.length, app.archives.length===1?'':'s'):t("No backups listed")}}</span></div><div v-if="app.archives.length" class="file-list"><div class="file-list-head"><span>{{ t("Name") }}</span><span>{{ t("Last synced") }}</span><span>{{ t("Size") }}</span><span></span></div><div v-for="archive in app.archives" :key="archive.path" class="file-row file-row-functional" :class="{selected:selectedPaths.has(archive.path)}" @contextmenu.prevent.stop="!selecting&&!batchBusy&&(menuId=`synced:${archive.path}`)"><button class="row-main-button" :disabled="batchBusy" :aria-pressed="selecting?selectedPaths.has(archive.path):undefined" @click="selecting?toggle(archiveObject(archive)):openSyncedArchive(archive.path,app.name)"><span class="row-name"><span v-if="selecting" class="selection-check inline" :class="{checked:selectedPaths.has(archive.path)}"><Check v-if="selectedPaths.has(archive.path)" :size="13"/></span><span class="row-icon" :class="fileVisualClass(syncedDeviceName(archive.deviceRoot),'folder')" :data-file-badge="fileBadge(syncedDeviceName(archive.deviceRoot),'folder')"><component :is="fileIcon(syncedDeviceName(archive.deviceRoot),'folder')" :size="28"/></span><strong>{{syncedDeviceName(archive.deviceRoot)}}</strong><small v-if="archive.legacy" class="row-note">{{ t("Earlier backup · iOS/{0}", app.name) }}</small></span><span>{{archive.modifiedAt?shortDate(archive.modifiedAt):'—'}}</span><span>{{archive.size?formatSize(archive.size):'—'}}</span><span class="row-status"></span></button><button v-if="!selecting" class="icon-button row-more" :aria-label="t(&quot;More actions for {0}&quot;, syncedDeviceName(archive.deviceRoot))" @click.stop="menuId=menuId===`synced:${archive.path}`?null:`synced:${archive.path}`"><Ellipsis :size="18"/></button><div v-if="!selecting&&menuId===`synced:${archive.path}`" class="item-action-menu" role="menu" @click.stop="menuId=null"><button :disabled="syncedBusy||batchBusy" @click="downloadBackup(archiveObject(archive))"><Download :size="16"/>{{t("Download")}}</button><button :disabled="syncedBusy||batchBusy" @click="copyBackup(archiveObject(archive))"><Copy :size="16"/>{{t("Copy to")}}</button><button @click="detailsPath=archive.path"><Info :size="16"/>{{ t("Details") }}</button><button class="danger-menu-item" :disabled="syncedBusy||batchBusy" @click="trashBackup(archiveObject(archive))"><Trash2 :size="16"/>{{ t("Move to Trash") }}</button></div></div></div><div v-if="!app.archives.length" class="empty-state compact-empty"><p>{{ t("Turn on {0} in Auto sync on your phone to copy it here.", app.name) }}</p></div></div>
          </template>
          <template v-else>
            <FilePagination v-if="objects.length>25" :page="page" :page-size="pageSize" :total="objects.length" @page="page=$event" @page-size="pageSize=$event;page=1"/>
            <div v-if="syncedListing" class="empty-state roomy-empty" role="status"><RefreshCw :size="25" class="preview-spinner"/><p>{{ t("Loading this backup folder…") }}</p></div>
            <div v-else-if="!syncedObjects.length" class="empty-state"><h3>{{ t("This folder is empty") }}</h3></div>
            <div v-else-if="viewMode==='grid'" class="file-grid"><FileGridCard v-for="object in pagedObjects" :key="object.path"
              :name="object.display_name" :kind="remoteMediaKind(object)" :mime-type="object.media_type"
              :thumbnail="syncedThumbs[object.path]" :detail="object.kind==='folder' ? t('Folder') : formatSize(Number(object.plaintext_size)||0)"
              :selecting="selecting" :selected="selectedPaths.has(object.path)" :selection-disabled="batchBusy"
              @click="activate(object)" @keydown.enter="activate(object)" @contextmenu.prevent="!selecting&&!batchBusy&&(menuId=`backup:${object.path}`)"
              @select="toggle(object)" @menu="menuId=menuId===`backup:${object.path}`?null:`backup:${object.path}`"
              @thumbnail-error="delete syncedThumbs[object.path]">
              <template #menu><div v-if="!selecting&&menuId===`backup:${object.path}`" class="item-action-menu card-action-menu" role="menu" @click.stop="menuId=null"><button :disabled="syncedBusy||batchBusy" @click="downloadBackup(object)"><Download :size="16"/>{{ t("Download") }}</button><button :disabled="syncedBusy||batchBusy" @click="copyBackup(object)"><Copy :size="16"/>{{ t("Copy to") }}</button><button @click="detailsPath=object.path"><Info :size="16"/>{{ t("Details") }}</button><button class="danger-menu-item" :disabled="syncedBusy||batchBusy" @click="trashBackup(object)"><Trash2 :size="16"/>{{ t("Move to Trash") }}</button></div></template>
            </FileGridCard></div>
            <div v-else class="file-list"><div class="file-list-head"><span>{{ t("Name") }}</span><span>{{ t("Modified") }}</span><span>{{ t("Size") }}</span><span></span></div><div v-for="object in pagedObjects" :key="object.path" class="file-row file-row-functional" :class="{selected:selectedPaths.has(object.path)}" @contextmenu.prevent="!selecting&&!batchBusy&&(menuId=`backup:${object.path}`)"><button class="row-main-button" :aria-pressed="selecting?selectedPaths.has(object.path):undefined" @click="activate(object)"><span class="row-name"><span v-if="selecting" class="selection-check inline" :class="{checked:selectedPaths.has(object.path)}" @click.stop="toggle(object)"><Check v-if="selectedPaths.has(object.path)" :size="13"/></span><span class="row-icon" :class="fileVisualClass(object.display_name,remoteMediaKind(object),object.media_type)" :data-file-badge="fileBadge(object.display_name,remoteMediaKind(object),object.media_type)"><img v-if="syncedThumbs[object.path]" class="row-thumbnail" :src="syncedThumbs[object.path]" :alt="object.display_name" @error="delete syncedThumbs[object.path]"/><component v-else :is="fileIcon(object.display_name,remoteMediaKind(object),object.media_type)" :size="28"/><span v-if="['video','audio'].includes(remoteMediaKind(object))" class="media-cover-play compact"><Play :size="10" fill="currentColor"/></span></span><strong>{{object.display_name}}</strong></span><span>{{object.modified_at?new Date(object.modified_at).toLocaleDateString(language):'—'}}</span><span>{{object.kind==='folder'?t("Folder"):formatSize(Number(object.plaintext_size)||0)}}</span><span class="row-status"></span></button><button v-if="!selecting" class="icon-button row-more" :aria-label="t(&quot;More actions for {0}&quot;, object.display_name)" @click.stop="menuId=menuId===`backup:${object.path}`?null:`backup:${object.path}`"><Ellipsis :size="18"/></button><div v-if="!selecting&&menuId===`backup:${object.path}`" class="item-action-menu" role="menu" @click.stop="menuId=null"><button :disabled="syncedBusy||batchBusy" @click="downloadBackup(object)"><Download :size="16"/>{{ t("Download") }}</button><button :disabled="syncedBusy||batchBusy" @click="copyBackup(object)"><Copy :size="16"/>{{ t("Copy to") }}</button><button @click="detailsPath=object.path"><Info :size="16"/>{{ t("Details") }}</button><button class="danger-menu-item" :disabled="syncedBusy||batchBusy" @click="trashBackup(object)"><Trash2 :size="16"/>{{ t("Move to Trash") }}</button></div></div></div>
            <FilePagination v-if="objects.length>25" :page="page" :page-size="pageSize" :total="objects.length" @page="page=$event" @page-size="pageSize=$event;page=1"/>
          </template>
          <FileDetailsDrawer v-if="details&&!modal" :name="details.display_name" :kind="remoteMediaKind(details)" :mime-type="details.media_type"
            :thumbnail="syncedThumbs[details.path]" :size="details.kind==='folder'?undefined:formatSize(Number(details.plaintext_size)||0)"
            :modified="details.modified_at?new Date(details.modified_at).toLocaleDateString(language):'—'"
            :location="details.parent_path" @close="detailsPath=null"/>
        </section>
</template>
