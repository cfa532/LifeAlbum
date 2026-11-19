<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref } from "vue";
import { fileIcon, type Kind } from "./fileVisuals";
const props = defineProps<{ name: string; kind: Kind; load: (signal: AbortSignal) => Promise<string>; src?: string; iconSize?: number }>();
const target = ref<HTMLElement | null>(null), ready = ref("");
const controller=new AbortController();
let observer: IntersectionObserver | undefined, alive = true;
onMounted(() => {
  if (!["image", "video"].includes(props.kind) || !target.value) return;
  observer = new IntersectionObserver(entries => {
    if (!entries.some(entry => entry.isIntersecting)) return;
    observer?.disconnect();
    void props.load(controller.signal).then(url => { if (alive) ready.value = url; }).catch(() => {});
  }, { rootMargin: "120px" });
  observer.observe(target.value);
});
onBeforeUnmount(() => { alive = false; controller.abort(); observer?.disconnect(); });
</script>
<template>
 <span ref="target" class="shared-thumbnail-content"><img v-if="src||ready" class="content-thumbnail" :src="src||ready" :alt="name"/><component v-else :is="fileIcon(name,kind)" :size="iconSize??48"/></span>
</template>
<style scoped>
.shared-thumbnail-content { display:flex;align-items:center;justify-content:center;width:100%;height:100%; }
</style>
