<script setup lang="ts">
// Lets the owner frame a new profile picture: drag the photo, zoom with the slider, the mouse wheel
// or a two-finger pinch. The circle is what the profile shows; the result is that square, drawn at a
// fixed size, so the uploaded avatar is small and already framed. Zoom 1 makes the photo just cover
// the circle; zooming out shrinks it until the whole photo fits, leaving a white margin around it.
import { computed, onMounted, ref } from "vue";
import { RefreshCw } from "lucide-vue-next";
import { t } from "./i18n";

const props = defineProps<{ source: string }>();
const emit = defineEmits<{ cancel: []; apply: [photo: Blob] }>();

const STAGE = 280;
const OUTPUT = 512;
const MAX_ZOOM = 4;
const MIN_ZOOM = 0.5;

const image = ref<HTMLImageElement | null>(null);
const natural = ref({ width: 0, height: 0 });
const zoom = ref(1);
const offset = ref({ x: 0, y: 0 });
const busy = ref(false);
const failed = ref(false);

// The smallest scale at which the photo still covers the whole circle.
const baseScale = computed(() => natural.value.width ? STAGE / Math.min(natural.value.width, natural.value.height) : 1);
const scale = computed(() => baseScale.value * zoom.value);

// The smallest zoom: the whole photo inside the square, or half the covering size, whichever is
// smaller, so that even a square photo can be shrunk.
const minZoom = computed(() => natural.value.width ? Math.min(MIN_ZOOM, Math.min(natural.value.width, natural.value.height) / Math.max(natural.value.width, natural.value.height)) : MIN_ZOOM);

// A photo larger than the circle may not leave it partly empty; a smaller one stays centred.
function clamp(point: { x: number; y: number }) {
  const limitX = Math.max(0, (natural.value.width * scale.value - STAGE) / 2);
  const limitY = Math.max(0, (natural.value.height * scale.value - STAGE) / 2);
  return { x: Math.min(limitX, Math.max(-limitX, point.x)), y: Math.min(limitY, Math.max(-limitY, point.y)) };
}
function setZoom(next: number) {
  zoom.value = Math.min(MAX_ZOOM, Math.max(minZoom.value, next));
  offset.value = clamp(offset.value);
}

const imageStyle = computed(() => ({
  width: `${natural.value.width * scale.value}px`,
  height: `${natural.value.height * scale.value}px`,
  transform: `translate(calc(-50% + ${offset.value.x}px), calc(-50% + ${offset.value.y}px))`,
}));

function loaded() {
  const element = image.value;
  if (element) natural.value = { width: element.naturalWidth, height: element.naturalHeight };
}

// One pointer drags; two pointers pinch.
const pointers = new Map<number, { x: number; y: number }>();
let pinchStart = 0;
let pinchZoom = 1;
function pinchDistance() {
  const [a, b] = [...pointers.values()];
  return Math.hypot(a.x - b.x, a.y - b.y);
}
function down(event: PointerEvent) {
  (event.currentTarget as HTMLElement).setPointerCapture(event.pointerId);
  pointers.set(event.pointerId, { x: event.clientX, y: event.clientY });
  if (pointers.size === 2) { pinchStart = pinchDistance(); pinchZoom = zoom.value; }
}
function move(event: PointerEvent) {
  const previous = pointers.get(event.pointerId);
  if (!previous) return;
  pointers.set(event.pointerId, { x: event.clientX, y: event.clientY });
  if (pointers.size === 2 && pinchStart > 0) { setZoom(pinchZoom * pinchDistance() / pinchStart); return; }
  offset.value = clamp({ x: offset.value.x + event.clientX - previous.x, y: offset.value.y + event.clientY - previous.y });
}
function up(event: PointerEvent) { pointers.delete(event.pointerId); pinchStart = 0; }
function wheel(event: WheelEvent) { setZoom(zoom.value * Math.exp(-event.deltaY / 400)); }

async function apply() {
  const element = image.value;
  if (!element || busy.value) return;
  busy.value = true;
  failed.value = false;
  // The photo as framed on the stage, scaled up to the output size.
  const ratio = OUTPUT / STAGE;
  const width = natural.value.width * scale.value * ratio;
  const height = natural.value.height * scale.value * ratio;
  const left = (OUTPUT - width) / 2 + offset.value.x * ratio;
  const top = (OUTPUT - height) / 2 + offset.value.y * ratio;
  const canvas = document.createElement("canvas");
  canvas.width = canvas.height = OUTPUT;
  const context = canvas.getContext("2d");
  if (!context) { busy.value = false; failed.value = true; return; }
  // JPEG has no transparency: a transparent PNG, or the margin left by zooming out, would turn black.
  context.fillStyle = "#fff";
  context.fillRect(0, 0, OUTPUT, OUTPUT);
  context.drawImage(element, left, top, width, height);
  canvas.toBlob((blob) => {
    busy.value = false;
    if (blob) emit("apply", blob); else failed.value = true;
  }, "image/jpeg", 0.9);
}

onMounted(() => { if (image.value?.complete) loaded(); });
</script>

<template>
  <div class="avatar-crop-layer" @click.self="emit('cancel')">
  <div class="avatar-crop" role="dialog" aria-modal="true" aria-labelledby="avatar-crop-title" @keydown.esc.stop="emit('cancel')">
    <h3 id="avatar-crop-title">{{ t("Adjust profile picture") }}</h3>
    <div class="avatar-crop-stage" :style="{ width: `${STAGE}px`, height: `${STAGE}px` }"
      @pointerdown="down" @pointermove="move" @pointerup="up" @pointercancel="up" @wheel.prevent="wheel">
      <img ref="image" :src="props.source" alt="" draggable="false" :style="imageStyle" @load="loaded"/>
      <span class="avatar-crop-mask" aria-hidden="true"></span>
    </div>
    <label class="avatar-crop-zoom">{{ t("Zoom") }}
      <input type="range" :min="minZoom" :max="MAX_ZOOM" step="0.01" :value="zoom" :aria-label="t('Zoom')" @input="setZoom(Number(($event.target as HTMLInputElement).value))"/>
    </label>
    <p v-if="failed" class="profile-avatar-error" role="alert">{{ t("That image could not be opened.") }}</p>
    <div class="avatar-crop-actions">
      <button class="secondary-button" type="button" :disabled="busy" @click="emit('cancel')">{{ t("Cancel") }}</button>
      <button class="primary-button" type="button" :disabled="busy || !natural.width" @click="apply"><RefreshCw v-if="busy" class="preview-spinner" :size="16"/>{{ t("Use photo") }}</button>
    </div>
  </div>
  </div>
</template>
