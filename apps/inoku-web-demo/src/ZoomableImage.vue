<script setup lang="ts">
// A full-screen photo opens fit to the screen, which makes a very long image (a
// chat or page screenshot) a thin sliver. This lets it be enlarged and moved:
//   double-click or double-tap: enlarge until the photo fills the screen across its
//     short side, or to its own pixels if that comes first; again returns to fit
//   pinch, or Ctrl/Cmd + wheel: zoom around the pointer. A mouse wheel notch also zooms.
//   drag or trackpad scroll: move the enlarged photo
// The limit follows the photo: twice its own pixels, however small it fits on screen.
// Every viewer shares this component; class, key and data attributes reach the <img>.
import { computed, ref, watch } from "vue";

const props = defineProps<{ src: string; alt?: string }>();
const image = ref<HTMLImageElement>();
const scale = ref(1), x = ref(0), y = ref(0), dragging = ref(false);
const pointers = new Map<number, { x: number; y: number }>();
let pinchSpan = 0, travelled = 0, lastTap = 0, tapX = 0, tapY = 0;

const transform = computed(() => scale.value === 1 ? undefined : `translate(${x.value}px, ${y.value}px) scale(${scale.value})`);

// The picture's size when fit, inside the <img> box that object-fit centres it in.
function measure() {
  const element = image.value!;
  const width = element.naturalWidth || element.clientWidth || 1, height = element.naturalHeight || element.clientHeight || 1;
  const fit = Math.min(element.clientWidth / width, element.clientHeight / height) || 1;
  const stage = element.parentElement!.getBoundingClientRect();
  return { fit, width: width * fit, height: height * fit, stage };
}

function keepInView() {
  const { width, height, stage } = measure();
  const reachX = Math.max(0, (width * scale.value - stage.width) / 2), reachY = Math.max(0, (height * scale.value - stage.height) / 2);
  x.value = Math.min(reachX, Math.max(-reachX, x.value));
  y.value = Math.min(reachY, Math.max(-reachY, y.value));
}

// Holds the point under the pointer still while the scale changes.
function zoomTo(next: number, clientX: number, clientY: number) {
  const box = image.value!.getBoundingClientRect();
  const limit = Math.max(6, 2 / measure().fit);
  const target = Math.min(limit, Math.max(1, next));
  const fromCentreX = clientX - (box.left + box.width / 2 - x.value), fromCentreY = clientY - (box.top + box.height / 2 - y.value);
  x.value = fromCentreX - (fromCentreX - x.value) * target / scale.value;
  y.value = fromCentreY - (fromCentreY - y.value) * target / scale.value;
  scale.value = target;
  keepInView();
}

function toggleZoom(clientX: number, clientY: number) {
  if (scale.value > 1) { scale.value = 1; x.value = 0; y.value = 0; return; }
  const { fit, width, height, stage } = measure();
  const fill = Math.max(stage.width / width, stage.height / height);
  zoomTo(Math.min(Math.max(2, fill), Math.max(2, 1 / fit)), clientX, clientY);
}

function wheel(event: WheelEvent) {
  const notch = Math.abs((event as WheelEvent & { wheelDeltaY?: number }).wheelDeltaY ?? 0);
  const mouse = event.deltaMode !== 0 || (notch >= 120 && notch % 120 === 0);
  if (event.ctrlKey || event.metaKey || mouse) {
    // A pinch on a trackpad arrives as Ctrl + wheel with small deltas.
    const lines = event.deltaMode === 1 ? event.deltaY * 33 : event.deltaY;
    zoomTo(scale.value * Math.exp(-lines / (event.ctrlKey && !mouse ? 100 : 400)), event.clientX, event.clientY);
  } else if (scale.value > 1) {
    x.value -= event.deltaX;
    y.value -= event.deltaY;
    keepInView();
  }
}

function span() {
  const [first, second] = [...pointers.values()];
  return Math.hypot(first.x - second.x, first.y - second.y);
}

function pointerDown(event: PointerEvent) {
  if (event.button !== 0) return;
  image.value!.setPointerCapture(event.pointerId);
  pointers.set(event.pointerId, { x: event.clientX, y: event.clientY });
  if (pointers.size === 1) travelled = 0;
  if (pointers.size === 2) { pinchSpan = span(); travelled = Infinity; }
  dragging.value = pointers.size === 1 && scale.value > 1;
}

function pointerMove(event: PointerEvent) {
  const held = pointers.get(event.pointerId);
  if (!held) return;
  const moveX = event.clientX - held.x, moveY = event.clientY - held.y;
  held.x = event.clientX; held.y = event.clientY;
  travelled += Math.abs(moveX) + Math.abs(moveY);
  if (pointers.size === 2) {
    const [first, second] = [...pointers.values()];
    const now = span();
    if (pinchSpan > 0) zoomTo(scale.value * now / pinchSpan, (first.x + second.x) / 2, (first.y + second.y) / 2);
    pinchSpan = now;
  } else if (scale.value > 1) {
    x.value += moveX;
    y.value += moveY;
    keepInView();
  }
}

function pointerUp(event: PointerEvent) {
  if (!pointers.delete(event.pointerId)) return;
  dragging.value = false;
  if (pointers.size > 0 || event.type !== "pointerup") return;
  if (travelled > 8) { lastTap = 0; return; }
  const now = event.timeStamp;
  if (now - lastTap < 350 && Math.hypot(event.clientX - tapX, event.clientY - tapY) < 30) {
    lastTap = 0;
    toggleZoom(event.clientX, event.clientY);
  } else { lastTap = now; tapX = event.clientX; tapY = event.clientY; }
}

// The same photo keeps its zoom when its cover is replaced by the full picture.
watch(() => props.alt, () => { scale.value = 1; x.value = 0; y.value = 0; });
</script>

<template>
  <img ref="image" class="zoomable-image" :class="{ zoomed: scale > 1, dragging }" :src="src" :alt="alt" :style="{ transform }" draggable="false"
    @wheel.prevent="wheel" @pointerdown="pointerDown" @pointermove="pointerMove" @pointerup="pointerUp" @pointercancel="pointerUp"/>
</template>

<style scoped>
.zoomable-image { cursor: zoom-in; touch-action: none; user-select: none; -webkit-user-select: none; }
.zoomable-image.zoomed { cursor: grab; border-radius: 0; box-shadow: none; }
.zoomable-image.dragging { cursor: grabbing; }
</style>
