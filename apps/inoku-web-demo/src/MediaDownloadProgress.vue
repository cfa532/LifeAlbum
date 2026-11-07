<script setup lang="ts">
import { t } from "./i18n";
defineProps<{ value: number | null }>();
</script>
<template>
  <div class="media-progress-status" :class="{ 'media-progress-indeterminate': value === null || value >= 1 }" role="status"><progress :value="value === null || value >= 1 ? undefined : Math.max(0, value)" :max="1" :aria-label="value !== null && value >= 1 ? t('Rendering…') : t('Downloading…')"/></div>
</template>
<style scoped>
.media-progress-status { position:absolute;inset:auto 0 0;z-index:6;pointer-events:none; }
progress { display:block;width:100%;height:4px;margin:0;border:0;border-radius:0;appearance:none;background:rgba(255,255,255,.22);color:#fff; }
progress::-webkit-progress-bar { background:rgba(255,255,255,.22); }
progress::-webkit-progress-value { background:#fff; }
progress::-moz-progress-bar { background:#fff; }
.media-progress-indeterminate { background:linear-gradient(90deg,transparent,rgba(255,255,255,.9),transparent) 0 0 / 40% 100% no-repeat,rgba(255,255,255,.22);animation:download-wait 1.2s linear infinite; }
.media-progress-indeterminate progress { opacity:0; }
@keyframes download-wait { from { background-position:-70% 0; } to { background-position:170% 0; } }
@media (prefers-reduced-motion:reduce) { .media-progress-indeterminate { animation:none;background-position:center; } }
</style>
