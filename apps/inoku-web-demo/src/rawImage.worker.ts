import { LibRaw } from "@colorhythm/libraw-wasm";
import wasmUrl from "@colorhythm/libraw-wasm/libraw.wasm?url";

// A dedicated worker keeps sensor decoding off the UI thread. Its owner terminates
// it after each image so the decoder's large WASM heap cannot accumulate.
self.onmessage = async ({ data: buffer }: MessageEvent<ArrayBuffer>) => {
  let decoder: LibRaw | undefined;
  try {
    const response = await fetch(wasmUrl);
    if (!response.ok) throw new Error("RAW decoder unavailable");
    await LibRaw.initialize(await response.arrayBuffer());
    decoder = new LibRaw();
    await decoder.waitUntilReady();
    decoder.open(buffer);
    // Prefer the camera's rendered JPEG; some DNGs contain only sensor pixels.
    try {
      decoder.unpackThumb();
      const thumbnail = decoder.dcrawMakeMemThumb();
      if (thumbnail.type_ === "LIBRAW_IMAGE_JPEG" && thumbnail.data.length) {
        self.postMessage({ blob: new Blob([new Uint8Array(thumbnail.data)], { type: "image/jpeg" }) });
        return;
      }
    } catch { /* Decode the sensor image when no JPEG preview is present. */ }
    decoder.setHalfSize(1);
    decoder.setUseCameraWb(1);
    decoder.setOutputColor(1);
    decoder.setOutputBps(8);
    decoder.unpack();
    decoder.dcrawProcess();
    const image = decoder.dcrawMakeMemImage();
    const { width, height, colors, bits, data } = image;
    const pixels = width * height;
    if (image.type_ !== "LIBRAW_IMAGE_BITMAP" || bits !== 8 || !Number.isSafeInteger(pixels) ||
        width <= 0 || height <= 0 || pixels > 32_000_000 || ![1, 3, 4].includes(colors) || data.length < pixels * colors) {
      throw new Error("Unsupported RAW image output");
    }
    const rgba = new Uint8ClampedArray(pixels * 4);
    for (let pixel = 0; pixel < pixels; pixel++) {
      const source = pixel * colors, target = pixel * 4;
      rgba[target] = data[source]!;
      rgba[target + 1] = data[source + (colors === 1 ? 0 : 1)]!;
      rgba[target + 2] = data[source + (colors === 1 ? 0 : 2)]!;
      rgba[target + 3] = 255;
    }
    const canvas = new OffscreenCanvas(width, height);
    const context = canvas.getContext("2d");
    if (!context) throw new Error("Image preview unavailable");
    context.putImageData(new ImageData(rgba, width, height), 0, 0);
    self.postMessage({ blob: await canvas.convertToBlob({ type: "image/jpeg", quality: 0.9 }) });
  } catch {
    self.postMessage({ error: "This RAW image could not be decoded. Download it to open it in another app." });
  } finally {
    decoder?.dispose();
  }
};
