<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref } from "vue";
import type { NetworkDrive, NetworkEntry } from "./networkDrives";

const props = defineProps<{ drive: NetworkDrive; entry: NetworkEntry; poster?: string; audio?: boolean }>();
const emit = defineEmits<{ failure: [message: string] }>();
const media = ref<HTMLMediaElement>();
let closed = false, dispose: (() => void) | undefined;
onMounted(async () => {
  try {
    const { streamNetworkMedia } = await import("./networkMedia");
    if (!closed && media.value) dispose = streamNetworkMedia(media.value, props.drive, props.entry, message => emit("failure", message));
  } catch (error) { if (!closed) emit("failure", (error as Error).message); }
});
onBeforeUnmount(() => { closed = true; dispose?.(); });
</script>

<template>
  <audio v-if="audio" ref="media" controls autoplay />
  <video v-else ref="media" class="preview-video" :poster="poster" controls autoplay playsinline />
</template>
