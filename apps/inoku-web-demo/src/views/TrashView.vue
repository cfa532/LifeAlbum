<script lang="ts">
// A view of the app, fetched when it is first shown. Its markup uses the app's own state, which
// App.vue provides as one object: the setup result is unwrapped like <script setup> bindings, so
// the template reads and writes the same refs and calls the same functions as before.
import { inject } from "vue";
import { Trash2, Info, ArchiveRestore, Grid2X2, LayoutList } from "lucide-vue-next";
import FileGridCard from "../FileGridCard.vue";
export default {
  components: { FileGridCard, Trash2, Info, ArchiveRestore, Grid2X2, LayoutList },
  setup: () => inject<Record<string, unknown>>("lifedrive-app")!,
};
</script>

<template>
<section class="page inner-page trash-page"><div class="page-title-row"><div><p class="eyebrow">{{ t("RECOVERY") }}</p><h1>{{ t("Trash") }}</h1></div><div class="browser-tools"><div class="view-toggle"><button :aria-label="t('Grid view')" :class="{active:trashViewMode==='grid'}" @click="trashViewMode='grid'"><Grid2X2 :size="17"/></button><button :aria-label="t('List view')" :class="{active:trashViewMode==='list'}" @click="trashViewMode='list'"><LayoutList :size="18"/></button></div><button class="danger-quiet" :disabled="!trashItems.length||trashInFlight.size>0" @click="emptyTrash"><Trash2 :size="17"/>{{ t("Empty trash") }}</button></div></div><div class="notice-card"><Info :size="18"/>{{ t("Permanent deletion cannot be undone.") }}</div><div v-if="trashItems.length&&trashViewMode==='grid'" class="file-grid"><FileGridCard v-for="item in trashItems" :key="item.id"
    :name="item.name" :kind="item.kind" :mime-type="item.mimeType" :accent="item.accent"
    :thumbnail="trashThumbs[item.id]" :detail="item.size + ' · ' + item.modified"
    @contextmenu.prevent.stop="menuId=`trash:${item.id}`" @menu="menuId=menuId===`trash:${item.id}`?null:`trash:${item.id}`"
    @thumbnail-error="delete trashThumbs[item.id]">
    <template #menu><div v-if="menuId===`trash:${item.id}`" class="item-action-menu card-action-menu" role="menu" @click.stop="menuId=null"><button :disabled="trashInFlight.has(item.id)" @click="restore(item)"><ArchiveRestore :size="16"/>{{ t("Restore") }}</button><button class="danger-menu-item" :disabled="trashInFlight.has(item.id)" @click="deleteForever(item)"><Trash2 :size="16"/>{{ t("Delete forever") }}</button></div></template>
  </FileGridCard></div><div v-else class="panel trash-panel"><div class="file-list-head"><span>{{ t("Name") }}</span><span>{{ t("Deleted") }}</span><span>{{ t("Size") }}</span><span></span></div><div v-for="item in trashItems" :key="item.id" class="trash-row"><span class="row-name"><span class="row-icon" :class="[item.accent,fileVisualClass(item.name,item.kind,item.mimeType)]" :data-file-badge="fileBadge(item.name,item.kind,item.mimeType)"><img v-if="trashThumbs[item.id]" class="row-thumbnail" :src="trashThumbs[item.id]" :alt="item.name" @error="delete trashThumbs[item.id]"/><component v-else :is="fileIcon(item.name,item.kind,item.mimeType)" :size="23"/></span><span><strong>{{item.name}}</strong><small>{{item.detail}}</small></span></span><span class="trash-deleted"><span class="trash-meta-label">{{ t("Deleted") }}: </span>{{item.modified}}</span><span class="trash-size"><span class="trash-meta-label">{{ t("Size") }}: </span>{{item.size}}</span><span class="trash-actions"><button :disabled="trashInFlight.has(item.id)" @click="restore(item)"><ArchiveRestore :size="16"/>{{ t("Restore") }}</button><button class="danger-text-button" :disabled="trashInFlight.has(item.id)" @click="deleteForever(item)">{{ t("Delete forever") }}</button></span></div><div v-if="!trashItems.length" class="empty-state"><h3>{{ t("Trash is empty") }}</h3></div></div></section>
</template>
