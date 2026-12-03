<script setup lang="ts">
// Where a move or a copy lands: every folder of Files, flat and by path, with Files
// itself first. The same layout as the phones' folder sheet (FolderPickerView on iOS,
// DestinationDialog on Android), so Move and Copy to look alike on every client.
import { t } from "./i18n";

defineProps<{ heading: string; folders: { id: string; path: string }[]; disabled?: boolean }>();
const destination = defineModel<string>({ required: true });
</script>

<template>
  <fieldset class="destination-list" :disabled="disabled">
    <legend>{{ heading }}</legend>
    <div class="destination-options" role="radiogroup">
      <label class="destination-option"><input v-model="destination" type="radio" value="root"/><span>{{ t("Files") }}</span></label>
      <label v-for="folder in folders" :key="folder.id" class="destination-option"><input v-model="destination" type="radio" :value="folder.id"/><span>{{ folder.path }}</span></label>
    </div>
  </fieldset>
</template>
