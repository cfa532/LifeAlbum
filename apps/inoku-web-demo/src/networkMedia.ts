import { createFile, type MP4BoxBuffer, type Track } from "mp4box";
import { t } from "./i18n";
import { householdGeneration, householdScope } from "./householdClient";
import { networkMediaSource, readNetworkRange, type NetworkDrive, type NetworkEntry } from "./networkDrives";

// The node answers reads of up to 4 MiB, one request at a time per app, so each round trip should
// carry as much as it can, and the next read should already be waiting when one finishes. A 90 s
// target lets a slow stretch of reads pass without the player catching up (it stalled at 1 MiB
// and 30 s ahead on a shared drive).
const READ_BYTES = 4 * 1024 * 1024;
const AHEAD_SECONDS = 90;
const BEHIND_SECONDS = 20;
const playbackError = () => new Error(t("This browser cannot play this media format. Download it instead."));

type TrackBuffer = { track: Track; source: SourceBuffer; pending: ArrayBuffer[]; initialization?: ArrayBuffer };

// Remux MP4 samples into browser media segments. Reads still go through the signed
// household API: no public file URL, service worker or new node endpoint is needed.
export function streamNetworkMedia(media: HTMLMediaElement, drive: NetworkDrive, entry: NetworkEntry, failed: (message: string) => void, readRange?: (entry:NetworkEntry,offset:number,count:number,signal?:AbortSignal)=>Promise<Uint8Array<ArrayBuffer>>): () => void {
  const Source = networkMediaSource();
  if (!Source) throw playbackError();
  const source = new Source(), parser = createFile();
  const lifetime = new AbortController(), signal = lifetime.signal;
  const scope = householdScope(), generation = householdGeneration();
  const tracks: TrackBuffer[] = [];
  const url = URL.createObjectURL(source);
  let read: AbortController | undefined, wake: (() => void) | undefined;
  // The read after the one in hand, started as soon as that one arrives.
  let prefetch: { offset: number; controller: AbortController; part: Promise<Uint8Array<ArrayBuffer>> } | undefined;
  let fragmented = false;
  let ready = false, nextOffset = 0, seekTime: number | undefined, parserFailure: Error | undefined;
  let metadataBytes = 0;

  const check = () => {
    signal.throwIfAborted();
    if (!readRange && (householdScope() !== scope || householdGeneration() !== generation)) throw new Error(t("The drive changed. Refresh it before retrying; local files are preserved."));
    if (parserFailure) throw parserFailure;
  };
  function fetchAt(offset: number) {
    const controller = new AbortController();
    const part = readRange ? readRange(entry, offset, READ_BYTES, controller.signal) : readNetworkRange(drive, entry, offset, READ_BYTES, controller.signal);
    part.catch(() => { /* a read nobody waits for anymore is dropped quietly */ });
    return { offset, controller, part };
  }
  function cancelReads() { read?.abort(); prefetch?.controller.abort(); prefetch = undefined; }
  function dispose() {
    if (signal.aborted) return;
    lifetime.abort(); cancelReads(); parser.stop(); wake?.();
    for (const track of tracks) track.pending.length = 0;
    media.pause(); media.removeAttribute("src"); media.load();
    URL.revokeObjectURL(url);
  }
  function fail(error: unknown) {
    if (signal.aborted) return;
    dispose();
    failed(error instanceof Error ? error.message : playbackError().message);
  }
  function waitForProgress() {
    return new Promise<void>(resolve => {
      const timer = window.setTimeout(done, 500);
      function done() { window.clearTimeout(timer); wake = undefined; resolve(); }
      wake = done;
    });
  }
  function update(buffer: SourceBuffer, operation: () => void): Promise<void> {
    check();
    return new Promise((resolve, reject) => {
      const clean = () => {
        buffer.removeEventListener("updateend", done); buffer.removeEventListener("error", error);
        signal.removeEventListener("abort", aborted);
      };
      const done = () => { clean(); resolve(); };
      const error = () => { clean(); reject(playbackError()); };
      const aborted = () => { clean(); reject(new DOMException("Closed", "AbortError")); };
      buffer.addEventListener("updateend", done, { once: true });
      buffer.addEventListener("error", error, { once: true });
      signal.addEventListener("abort", aborted, { once: true });
      try { operation(); } catch (failure) { clean(); reject(failure); }
    });
  }
  function ahead(buffer: SourceBuffer) {
    const ranges = buffer.buffered, time = media.currentTime;
    for (let i = 0; i < ranges.length; i++) {
      if (ranges.start(i) <= time + 0.1 && ranges.end(i) > time) return ranges.end(i) - time;
    }
    return 0;
  }
  async function drain() {
    for (const item of tracks) {
      if (item.initialization) {
        await update(item.source, () => item.source.appendBuffer(item.initialization!));
        item.initialization = undefined;
      }
      const cutoff = Math.max(0, media.currentTime - BEHIND_SECONDS);
      if (item.source.buffered.length && item.source.buffered.start(0) < cutoff) {
        await update(item.source, () => item.source.remove(0, cutoff));
      }
      while (item.pending.length && seekTime === undefined) {
        const segment = item.pending.shift()!;
        await update(item.source, () => item.source.appendBuffer(segment));
      }
    }
  }
  parser.onError = () => { parserFailure = playbackError(); };
  parser.onReady = info => {
    try {
      const selected = [info.videoTracks[0], info.audioTracks[0]].filter((track): track is Track => !!track);
      if (!selected.length) throw playbackError();
      for (const track of selected) {
        const mime = `${track.video ? "video" : "audio"}/mp4; codecs="${track.codec}"`;
        if (!Source.isTypeSupported(mime)) throw playbackError();
        const item: TrackBuffer = { track, source: source.addSourceBuffer(mime), pending: [] };
        tracks.push(item);
        parser.setSegmentOptions(track.id, item, { nbSamples: 50, rapAlignement: false, sizePerSegment: READ_BYTES });
      }
      fragmented = info.isFragmented;
      const duration = info.fragment_duration ? info.fragment_duration.num / info.fragment_duration.den : info.duration / info.timescale;
      if (Number.isFinite(duration) && duration > 0) source.duration = duration;
      for (const init of parser.initializeSegmentation("per-track")) (init.user as TrackBuffer).initialization = init.buffer;
      ready = true;
      parser.start();
    } catch (error) { parserFailure = error instanceof Error ? error : playbackError(); }
  };
  parser.onSegment = (id, user, buffer, nextSample) => {
    (user as TrackBuffer).pending.push(buffer);
    // The fragment owns its bytes now; discard source samples immediately.
    parser.releaseUsedSamples(id, nextSample);
  };

  async function pump() {
    while (!signal.aborted) {
      check();
      if (ready && seekTime !== undefined) {
        const target = seekTime;
        seekTime = undefined;
        parser.stop();
        for (const item of tracks) {
          item.pending.length = 0;
          // releaseUsedSamples keeps a cursor; reset it for backward seeks too.
          parser.releaseUsedSamples(item.track.id, parser.getTrackSamplesInfo(item.track.id).length);
          parser.releaseUsedSamples(item.track.id, 0);
          if (item.source.buffered.length) await update(item.source, () => item.source.remove(0, Infinity));
        }
        nextOffset = parser.seek(target, true).offset;
        parser.start();
      }
      await drain();
      if (seekTime !== undefined) continue;
      if (ready) {
        // Choose the least-buffered unfinished track. This also handles MP4s
        // whose audio and video bytes live in separate parts of the file.
        const needed = tracks.filter(item => {
          const track = parser.getTrackById(item.track.id);
          return track.nextSample < track.samples.length;
        }).sort((a, b) => ahead(a.source) - ahead(b.source));
        if (!needed.length) {
          if (!fragmented || nextOffset >= entry.size) {
            if (source.readyState === "open") source.endOfStream();
            await waitForProgress();
            continue;
          }
          if (tracks.every(item => ahead(item.source) >= AHEAD_SECONDS)) { await waitForProgress(); continue; }
        } else {
          if (ahead(needed[0].source) >= AHEAD_SECONDS) { await waitForProgress(); continue; }
          const track = parser.getTrackById(needed[0].track.id), sample = track.samples[track.nextSample];
          nextOffset = sample.offset + (sample.alreadyRead ?? 0);
        }
      }
      if (!Number.isSafeInteger(nextOffset) || nextOffset < 0 || nextOffset >= entry.size) throw playbackError();
      const current = prefetch?.offset === nextOffset ? prefetch : fetchAt(nextOffset);
      if (prefetch && prefetch !== current) prefetch.controller.abort();
      prefetch = undefined;
      read = current.controller;
      let part: Uint8Array<ArrayBuffer>;
      try { part = await current.part; }
      catch (error) { if (seekTime !== undefined && !signal.aborted) continue; throw error; }
      check();
      // Once playing, the next bytes are usually the ones after these: ask for them now, so the
      // node's one request slot is busy while this part is parsed and appended. A seek or a jump
      // to another track's bytes drops it.
      const after = nextOffset + part.byteLength;
      if (ready && seekTime === undefined && after < entry.size) prefetch = fetchAt(after);
      if (seekTime !== undefined) continue;
      // Follow the parser's offset while finding moov, skipping a large mdat
      // when the MP4's index is at the end instead of downloading the video.
      if (!ready) {
        metadataBytes += part.byteLength;
        if (metadataBytes > 64 * 1024 * 1024) throw playbackError();
      }
      const buffer = part.buffer as MP4BoxBuffer;
      buffer.fileStart = nextOffset;
      nextOffset = parser.appendBuffer(buffer);
      // Bound parser allocations as well as the browser's playback window.
      // Unusually large samples or indexes must not exhaust the tab's memory.
      const retainedBytes = parser.stream.buffers.reduce((sum, data) => sum + data.byteLength, 0) + parser.getAllocatedSampleDataSize();
      if (retainedBytes > 128 * 1024 * 1024) throw playbackError();
      check();
    }
  }
  media.addEventListener("seeking", () => {
    if (!ready || tracks.every(item => ahead(item.source) > 0)) { wake?.(); return; }
    seekTime = media.currentTime; cancelReads(); wake?.();
  }, { signal });
  media.addEventListener("timeupdate", () => wake?.(), { signal });
  media.addEventListener("error", () => fail(playbackError()), { signal });
  // A pairing change must stop playback, including bytes already buffered.
  window.addEventListener("lifedrive-content-reset", () => fail(new Error(t("The drive changed. Refresh it before retrying; local files are preserved."))), { signal });
  source.addEventListener("sourceopen", () => { void pump().catch(fail); }, { once: true, signal });
  media.disableRemotePlayback = true;
  media.src = url;
  return dispose;
}
