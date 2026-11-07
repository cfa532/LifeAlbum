<script setup lang="ts">
import { RefreshCw } from "lucide-vue-next";
import { t } from "./i18n";
</script>

<template>
  <div class="preview-video-loading" role="status" :aria-label="t('Loading video')">
    <RefreshCw class="preview-spinner" :size="32" aria-hidden="true" />
  </div>
</template>
