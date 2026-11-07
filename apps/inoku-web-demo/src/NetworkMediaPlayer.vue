<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref } from "vue";
import type { NetworkDrive, NetworkEntry } from "./networkDrives";
import VideoLoadingSpinner from "./VideoLoadingSpinner.vue";
import MediaDownloadProgress from "./MediaDownloadProgress.vue";

const props = defineProps<{ drive: NetworkDrive; entry: NetworkEntry; poster?: string; audio?: boolean }>();
const emit = defineEmits<{ failure: [message: string] }>();
const media = ref<HTMLMediaElement>(),waiting=ref(true);
let closed = false, dispose: (() => void) | undefined;
onMounted(async () => {
  try {
    const { streamNetworkMedia } = await import("./networkMedia");
    if (!closed && media.value) dispose = streamNetworkMedia(media.value, props.drive, props.entry, message => {waiting.value=false;emit("failure", message)});
  } catch (error) { waiting.value=false;if (!closed) emit("failure", (error as Error).message); }
});
onBeforeUnmount(() => { closed = true; dispose?.(); });
</script>

<template>
  <audio v-if="audio" ref="media" controls autoplay @waiting="waiting=true" @canplay="waiting=false" @playing="waiting=false" @error="waiting=false" />
  <video v-else ref="media" class="preview-video" :poster="poster" controls autoplay playsinline @waiting="waiting=true" @canplay="waiting=false" @playing="waiting=false" @error="waiting=false" />
  <VideoLoadingSpinner v-if="waiting && !audio"/>
  <MediaDownloadProgress v-if="waiting && audio" :value="1"/>
</template>
