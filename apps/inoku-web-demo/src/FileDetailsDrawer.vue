<script setup lang="ts">
// The details drawer of Files, for entries that are not Files items: network drives and device backups.
import { onBeforeUnmount, onMounted } from "vue";
import { X } from "lucide-vue-next";
import { fileBadge, fileIcon, fileVisualClass, type Kind } from "./fileVisuals";
import { t } from "./i18n";

defineProps<{ name: string; kind: Kind; mimeType?: string; thumbnail?: string; size?: string; modified: string; location: string }>();
const emit = defineEmits<{ close: [] }>();
function closeOnEscape(event: KeyboardEvent) { if (event.key === "Escape") emit("close"); }
onMounted(() => window.addEventListener("keydown", closeOnEscape));
onBeforeUnmount(() => window.removeEventListener("keydown", closeOnEscape));
</script>

<template>
  <aside class="details-drawer" :aria-label="t('File details')">
    <div class="drawer-header"><span>{{ t("Details") }}</span><button class="icon-button" :aria-label="t('Close details')" @click="emit('close')"><X :size="19"/></button></div>
    <div class="detail-preview" :class="fileVisualClass(name,kind,mimeType)" :data-file-badge="fileBadge(name,kind,mimeType)"><img v-if="thumbnail" :src="thumbnail" :alt="name"/><component :is="fileIcon(name,kind,mimeType)" v-else :size="68"/></div>
    <div class="drawer-body">
      <div class="detail-title"><component :is="fileIcon(name,kind,mimeType)" :size="22"/><h2>{{ name }}</h2></div>
      <dl>
        <div><dt>{{ t("Kind") }}</dt><dd>{{ t(kind) }}</dd></div>
        <div v-if="size"><dt>{{ t("Size") }}</dt><dd>{{ size }}</dd></div>
        <div><dt>{{ t("Modified") }}</dt><dd>{{ modified }}</dd></div>
        <div><dt>{{ t("Location") }}</dt><dd>{{ location }}</dd></div>
      </dl>
    </div>
  </aside>
</template>
