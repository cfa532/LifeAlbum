<script lang="ts">
// A view of the app, fetched when it is first shown. Its markup uses the app's own state, which
// App.vue provides as one object: the setup result is unwrapped like <script setup> bindings, so
// the template reads and writes the same refs and calls the same functions as before.
import { inject } from "vue";
import { Trash2, Info, ArchiveRestore } from "lucide-vue-next";
export default {
  components: { Trash2, Info, ArchiveRestore },
  setup: () => inject<Record<string, unknown>>("lifedrive-app")!,
};
</script>

<template>
<section class="page inner-page trash-page"><div class="page-title-row"><div><p class="eyebrow">{{ t("RECOVERY") }}</p><h1>{{ t("Trash") }}</h1><p>{{ t("Restore an item or remove it permanently.") }}</p></div><button class="danger-quiet" :disabled="!trashItems.length" @click="emptyTrash"><Trash2 :size="17"/>{{ t("Empty trash") }}</button></div><div class="notice-card"><Info :size="18"/>{{ t("Permanent deletion cannot be undone.") }}</div><div class="panel trash-panel"><div class="file-list-head"><span>{{ t("Name") }}</span><span>{{ t("Deleted") }}</span><span>{{ t("Size") }}</span><span></span></div><div v-for="item in trashItems" :key="item.id" class="trash-row"><span class="row-name"><span class="row-icon" :class="[item.accent,fileVisualClass(item.name,item.kind,item.mimeType)]" :data-file-badge="fileBadge(item.name,item.kind,item.mimeType)"><component :is="fileIcon(item.name,item.kind,item.mimeType)" :size="23"/></span><span><strong>{{item.name}}</strong><small>{{item.detail}}</small></span></span><span class="trash-deleted"><span class="trash-meta-label">{{ t("Deleted") }}: </span>{{item.modified}}</span><span class="trash-size"><span class="trash-meta-label">{{ t("Size") }}: </span>{{item.size}}</span><span class="trash-actions"><button @click="restore(item)"><ArchiveRestore :size="16"/>{{ t("Restore") }}</button><button class="danger-text-button" @click="deleteForever(item)">{{ t("Delete forever") }}</button></span></div><div v-if="!trashItems.length" class="empty-state"><h3>{{ t("Trash is empty") }}</h3></div></div></section>
</template>
