<script setup lang="ts">
import { Check, Ellipsis, Play } from "lucide-vue-next";
import { t } from "./i18n";
import { fileBadge, fileIcon, fileVisualClass, type Kind } from "./fileVisuals";

defineProps<{
  name: string;
  kind: Kind;
  detail: string;
  mimeType?: string;
  accent?: string;
  thumbnail?: string;
  selecting?: boolean;
  selected?: boolean;
  selectionDisabled?: boolean;
  decorativeFallback?: boolean;
  disabled?: boolean;
}>();

const emit = defineEmits<{
  select: [];
  menu: [];
  thumbnailError: [];
}>();
</script>

<template>
  <article class="file-card" :class="{ selected, selecting }" :tabindex="disabled ? -1 : 0" :aria-disabled="disabled || undefined"
    :aria-selected="selecting ? Boolean(selected) : undefined">
    <div class="thumbnail" :class="[accent, fileVisualClass(name, kind, mimeType)]"
      :data-file-badge="fileBadge(name, kind, mimeType)">
      <button v-if="selecting" class="selection-check" :class="{ checked: selected }"
        :disabled="selectionDisabled" :aria-label="t(selected ? 'Deselect' : 'Select') + ' ' + name"
        @click.stop="emit('select')">
        <Check v-if="selected" :size="15" />
      </button>
      <slot name="thumbnail">
        <img v-if="thumbnail" class="content-thumbnail" :src="thumbnail" :alt="name"
          @error="emit('thumbnailError')" />
        <template v-else-if="decorativeFallback && ['image', 'video', 'audio'].includes(kind)">
          <span v-if="kind === 'image'" class="landscape-shape"></span>
          <span v-else-if="kind === 'audio'" class="audio-wave"><i v-for="n in 9" :key="n"></i></span>
        </template>
        <component :is="fileIcon(name, kind, mimeType)" v-else :size="48" />
      </slot>
      <span v-if="kind === 'video' || kind === 'audio'" class="media-cover-play">
        <Play :size="21" fill="currentColor" />
      </span>
      <button v-if="!selecting" class="card-menu visible" :aria-label="t('More actions for {0}', name)"
        :disabled="disabled"
        @dblclick.stop @click.stop="emit('menu')">
        <Ellipsis :size="18" />
      </button>
    </div>
    <slot name="menu" />
    <div class="file-card-copy"><strong>{{ name }}</strong><span>{{ detail }}</span></div>
    <slot name="status" />
  </article>
</template>
