<script setup lang="ts">
import { t } from "./i18n";
import { computed } from "vue";
import { ChevronLeft, ChevronRight } from "lucide-vue-next";

const props = defineProps<{ page: number; pageSize: number; total: number }>();
const emit = defineEmits<{ page: [value: number]; pageSize: [value: number] }>();
const pageCount = computed(() => Math.max(1, Math.ceil(props.total / props.pageSize)));
const firstItem = computed(() => (props.page - 1) * props.pageSize + 1);
const lastItem = computed(() => Math.min(props.page * props.pageSize, props.total));

function jumpToPage(event: Event) {
  const input = event.target as HTMLInputElement;
  const value = Number(input.value);
  if (Number.isInteger(value) && value >= 1 && value <= pageCount.value) emit("page", value);
  else input.value = String(props.page);
}
</script>

<template>
  <nav class="file-pagination" :aria-label="t(&quot;Files pagination&quot;)">
    <span class="pagination-range" role="status">{{ t("{0}–{1} of {2} items", firstItem, lastItem, total) }}</span>
    <label class="pagination-size">{{ t("Per page") }}<select :value="pageSize" @change="emit('pageSize', Number(($event.target as HTMLSelectElement).value))">
        <option :value="25">25</option><option :value="50">50</option><option :value="100">100</option>
      </select>
    </label>
    <div class="pagination-navigation">
      <button class="secondary-button" :disabled="page <= 1" :aria-label="t(&quot;Previous page&quot;)" @click="emit('page', page - 1)"><ChevronLeft :size="17"/></button>
      <label class="pagination-page">{{ t("Page") }}<input :value="page" type="number" min="1" :max="pageCount" :aria-label="t(&quot;Page number&quot;)" @change="jumpToPage" @keydown.enter="jumpToPage"/>
        <span>{{ t("of {0}", pageCount) }}</span>
      </label>
      <button class="secondary-button" :disabled="page >= pageCount" :aria-label="t(&quot;Next page&quot;)" @click="emit('page', page + 1)"><ChevronRight :size="17"/></button>
    </div>
  </nav>
</template>

<style scoped>
.file-pagination { display: flex; flex-wrap: wrap; align-items: center; gap: 12px 20px; margin: 18px 0; color: var(--muted); font-size: 14px; }
.pagination-range { margin-right: auto; }
.pagination-size, .pagination-page, .pagination-navigation { display: flex; align-items: center; gap: 8px; }
select, input { min-height: 40px; border: 1px solid var(--line); border-radius: 9px; padding: 6px 8px; background: var(--surface); color: var(--ink); }
input { width: 5rem; }
.pagination-navigation button { min-width: 42px; padding: 0 10px; }
.pagination-navigation button:disabled { opacity: .4; cursor: not-allowed; }
@media (max-width: 560px) {
  .file-pagination { gap: 12px; }
  .pagination-navigation { width: 100%; justify-content: space-between; }
}
</style>
