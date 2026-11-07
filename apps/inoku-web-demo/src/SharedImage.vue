<script setup lang="ts">
import { computed, onMounted, ref } from "vue";
import { RefreshCw } from "lucide-vue-next";
import { t } from "./i18n";
import { useSharedImages } from "./sharedImageCache";
import { sharedImagePreview } from "./sharedImagePreview";
import { mediaResponseBlob } from "./mediaDownload";
import MediaDownloadProgress from "./MediaDownloadProgress.vue";

const props = defineProps<{ token: string; password: string; name: string; url: string }>();
const source = ref(""), error = ref(false);
const images = useSharedImages(async (_entry, signal, progress) => {
  const response = await fetch(props.url, { signal, credentials: "omit" });
  if (!response.ok || Number(response.headers.get("content-length")) > 128 * 1024 * 1024) throw new Error("Shared image unavailable");
  const blob = await mediaResponseBlob(response, 0, progress);
  if (blob.size > 128 * 1024 * 1024) throw new Error("Image too large");
  return blob;
}, sharedImagePreview(props.token, props.password));
const progress = computed(() => images.downloads.value[images.key({name:props.name,path:"/"})]);
onMounted(async () => {
  try { source.value = await images.get({ name: props.name, path: "/" }, true); }
  catch { error.value = true; }
});
</script>
<template>
  <img v-if="source" :src="source" :alt="name"/>
  <div v-else class="shared-image-status" :role="error ? 'alert' : 'status'">
    <p v-if="error">{{t("This file could not be opened from LifeDrive.")}}</p>
    <p v-else-if="progress === undefined"><RefreshCw class="preview-spinner" :size="24"/> {{t("Opening preview…")}}</p>
    <a v-if="progress === undefined" :href="url" download target="_blank" rel="noopener">{{t("Download")}}</a>
  </div>
  <MediaDownloadProgress v-if="progress !== undefined" :value="progress"/>
</template>
<style scoped>
.shared-image-status { color: #fff; text-align: center; padding: 24px; }
.shared-image-status p { display: flex; align-items: center; gap: 12px; }
.shared-image-status a { color: inherit; text-decoration: underline; }
</style>
