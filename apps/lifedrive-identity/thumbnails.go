package main

// Thumbnails are disposable private derivatives on this node, made on first view
// for photos and videos alike, from personal (IPFS) files and shared (SMB)
// drives, through this one engine: one format table, one FFmpeg pipeline, one
// disk cache and one reply shape. Every request resolves the caller's current
// catalog path or share path; knowing a content ID grants no access. Generation
// runs outside household_request and never calls RunMApp.
import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"image/jpeg"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const (
	posterMaxBytes   = 128 * 1024
	posterReadBudget = 32 * 1024 * 1024
	// A still image must be read whole to be decoded.
	posterImageBudget = 256 * 1024 * 1024
	posterDiskBudget  = 256 * 1024 * 1024
)

// thumbnailFormat names the FFmpeg demuxer for a file, chosen from its
// extension rather than accepting playlists or arbitrary input protocols
// disguised as media. "raw" is never given to FFmpeg: its embedded preview is used
// (thumbnails_raw.go), and "heif" is read through FFmpeg's mov demuxer from the
// file's own small thumbnail (thumbnails_heif.go). Empty means no thumbnail can be
// made here: the file keeps its icon, because browsing never reads an original.
func thumbnailFormat(path string) (format string, image bool) {
	switch strings.ToLower(filepath.Ext(path)) {
	case ".mov", ".mp4", ".m4v":
		return "mov", false
	case ".mkv", ".webm":
		return "matroska", false
	case ".avi":
		return "avi", false
	case ".wmv":
		return "asf", false
	case ".jpg", ".jpeg":
		return "jpeg_pipe", true
	case ".png":
		return "png_pipe", true
	case ".webp":
		return "webp_pipe", true
	case ".gif":
		return "gif", true
	case ".tif", ".tiff":
		return "tiff_pipe", true
	case ".dng", ".arw", ".sr2", ".srf", ".cr2", ".cr3", ".nef", ".nrw", ".raf", ".orf", ".rw2", ".pef",
		".srw", ".raw", ".rwl", ".3fr", ".fff", ".iiq", ".mos", ".kdc", ".dcr":
		return "raw", true
	case ".heic", ".heif":
		return "heif", true
	}
	return "", false
}

// thumbnailReply is the one answer shape for every source.
func thumbnailReply(data []byte) map[string]any {
	return map[string]any{"status": "ready", "bytes": data, "media_type": "image/jpeg"}
}

type posterJob struct {
	key, cid, format string
	size             int64
	image            bool
	// read fetches the file's bytes: the share's reader for a network cover, and
	// for a personal one the IPFS reader that run binds to the job's deadline.
	read func(start, count int64) ([]byte, error)
	// Network jobs acquire their SMB session only in the worker, outside RunMApp.
	generate func() ([]byte, int64, error)
	save     func([]byte) error
}

// chunk is how much one read fetches. A video is sampled, so its reads stay small;
// a photo is read whole, and fewer, larger reads save round trips on a share.
func (j posterJob) chunk() int64 {
	if j.image {
		return 1024 * 1024
	}
	return 64 * 1024
}

func (j posterJob) readBudget() int64 {
	if j.image {
		return posterImageBudget
	}
	return posterReadBudget
}

type posterCache struct {
	mu                    sync.Mutex
	root, ffmpeg, ffprobe string
	// Queued covers by key, personal and shared-drive alike, each with every
	// reason it is still wanted; see coverClaim. A worker takes the most urgent
	// one when it starts a cover, not when it was asked for. wake rouses an idle
	// worker; coverSeq orders asks.
	claims   map[string]*coverClaim
	wake     chan struct{}
	coverSeq uint64
	// When each device last asked for screen covers; see coverScreenTTL.
	screenAsked map[string]time.Time
	// Zero means running; a future time backs off failed generation.
	active map[string]time.Time
	// The newest page or ahead window each requester asked for, so an
	// outdated one's queued covers stop delaying the one now on screen.
	pages map[string]*coverPage
	read  func(ctx context.Context, cid string, start, count int64) ([]byte, error)
	// Formats already logged as unsupported; see noteUnsupported.
	unsupported map[string]bool
	// The bytes the cover directory holds, counted once and then kept up to
	// date by save, so a save need not list the directory; see save.
	diskMu      sync.Mutex
	diskBytes   int64
	diskCounted bool
}

type coverPage struct {
	id    string
	epoch uint64
}

// bumpCoverPage records the page a requester is looking at. A changed page
// invalidates the queued covers of the previous one; re-asks of the same page
// (retries while its covers are pending) keep it.
func (p *posterCache) bumpCoverPage(key, pageID string) uint64 {
	p.mu.Lock()
	defer p.mu.Unlock()
	page := p.pages[key]
	if page == nil {
		page = &coverPage{}
		p.pages[key] = page
	}
	if page.id != pageID {
		page.id, page.epoch = pageID, page.epoch+1
	}
	return page.epoch
}

// nextCoverEpoch starts a requester's new ahead window or folder listing. Every
// warm ask names the whole window ahead of the screen as it is now, and every
// folder open lists the whole folder, so each replaces the previous one
// outright: covers only the old one named stop waiting, and covers both name
// keep their place.
func (p *posterCache) nextCoverEpoch(key string) uint64 {
	p.mu.Lock()
	defer p.mu.Unlock()
	page := p.pages[key]
	if page == nil {
		page = &coverPage{}
		p.pages[key] = page
	}
	page.epoch++
	return page.epoch
}

// coverCacheDir is where node-made covers and video posters live: plain files
// in the service user's local cache directory, not the state directory, which
// can sit on a slow data disk -- on gen8 a FUSE NTFS disk, where listing the
// 11,500 covers took 1.7 s and every cover read and write is a FUSE call.
// Covers are disposable derivatives, so moving them only means each is made
// again the first time it is shown. The node ID keeps two services on one
// machine apart. A service with no user cache directory (a root unit without
// HOME) keeps them beside its state, where they always were.
func coverCacheDir(cfg config) string {
	if base, err := os.UserCacheDir(); err == nil {
		return filepath.Join(base, "lifedrive-identity", cfg.NodeID, "covers-v1")
	}
	return filepath.Join(cfg.StateDir, "video-posters-v1")
}

// thumbnails is the one cache and one queue every source shares.
func (rt *runtime) thumbnails() *posterCache {
	rt.postersOnce.Do(func() {
		ffmpeg, _ := exec.LookPath("ffmpeg")
		ffprobe, _ := exec.LookPath("ffprobe")
		p := &posterCache{root: coverCacheDir(rt.cfg), ffmpeg: ffmpeg, ffprobe: ffprobe,
			claims: map[string]*coverClaim{}, wake: make(chan struct{}, 1), screenAsked: map[string]time.Time{},
			active: map[string]time.Time{}, pages: map[string]*coverPage{}, read: rt.readContentContext, unsupported: map[string]bool{}}
		rt.posters = p
		for i := 0; i < coverWorkers; i++ {
			go p.workCovers()
		}
	})
	return rt.posters
}

// Cover workers draining the queue. A RAW cover costs the node a second or
// three of mostly serialized share access: measured on gen8, one worker ran
// jobs in 1.1 s, four in 2.8 s each and six in 4.5 s each, with fullscreen reads
// slowing alongside -- the share, not the node's CPU, is the limit, and extra
// workers only crowd the foreground. Two keep a cover decoding while another
// reads, without that crowd.
const coverWorkers = 2

// How long one cover may take, reads included.
const coverJobLimit = 30 * time.Second

// One cover starts about every half-second, so one finishes about every
// half-second: a steady stream reads as smooth progress, where several
// finishing together every few seconds reads as a page stuck, then jumping.
const coverStartPace = 500 * time.Millisecond

var (
	coverPaceMu sync.Mutex
	coverNextAt time.Time
)

// paceCoverStart queues this worker for the next half-second slot.
func paceCoverStart() {
	coverPaceMu.Lock()
	defer coverPaceMu.Unlock()
	if wait := time.Until(coverNextAt); wait > 0 {
		time.Sleep(wait)
		coverNextAt = coverNextAt.Add(coverStartPace)
	} else {
		coverNextAt = time.Now().Add(coverStartPace)
	}
}

// cached returns a stored thumbnail and renews its place in the disk budget.
func (p *posterCache) cached(key string) ([]byte, bool) {
	file := filepath.Join(p.root, key+".jpg")
	data, err := os.ReadFile(file)
	if err != nil || !validPoster(data) {
		return nil, false
	}
	_ = os.Chtimes(file, time.Now(), time.Now())
	return data, true
}

// forget removes every thumbnail whose key starts with prefix.
func (p *posterCache) forget(prefix string) {
	matches, _ := filepath.Glob(filepath.Join(p.root, prefix+"*.jpg"))
	for _, match := range matches {
		_ = os.Remove(match)
	}
}

// A shared drive's key carries a per-connection prefix so removing the
// connection discards its thumbnails; the rest changes with the file's version.
func networkThumbnailPrefix(userID, drive string) string {
	return "n" + digest(userID + "\x00" + drive)[:16] + "-"
}
func networkThumbnailKey(userID, drive, path, version string) string {
	return networkThumbnailPrefix(userID, drive) + digest(path + "\x00" + version)[:32]
}

// videoPoster serves the video_poster operation, which now also serves photos:
// the name is historical and old clients rely on it. The caller has resolved
// path to cid in the user's own catalog; knowing a content ID alone grants no
// access. A format this node cannot decode answers "unsupported" and the file
// keeps its icon. asker is whose repeated asks keep the cover wanted; see
// coverScreenTTL.
func (rt *runtime) videoPoster(u *user, asker, path, cid string, size int64) (map[string]any, error) {
	p := rt.thumbnails()
	format, image := thumbnailFormat(path)
	if format == "" || (image && size > posterImageBudget) {
		p.noteUnsupported(path, format)
		return map[string]any{"status": "unsupported", "retry_after": 300}, nil
	}
	if size <= 0 || !validSharedCID(cid) {
		return nil, fmt.Errorf("lifedrive.file.not_found")
	}
	key := digest(u.ID + "\x00" + cid)
	if data, ok := p.cached(key); ok {
		reply := thumbnailReply(data)
		reply["content_id"] = cid
		return reply, nil
	}
	if !p.canMake(format, image) {
		return map[string]any{"content_id": cid, "status": "unavailable", "retry_after": 300}, nil
	}
	state := p.claimCover(key, coverAsk{lane: laneScreen, asker: asker}, func() posterJob {
		return posterJob{key: key, cid: cid, format: format, size: size, image: image}
	})
	return map[string]any{"content_id": cid, "status": state.status, "retry_after": state.retryAfter}, nil
}

// noteUnsupported logs each format this node refuses, once per run: a refusal
// makes no job, so without this it would leave no trace. Only the extension is
// logged, never the name, and the set is bounded against odd extensions.
func (p *posterCache) noteUnsupported(path, format string) {
	reason := "format"
	if format != "" {
		reason = "too_large"
	}
	ext := strings.ToLower(filepath.Ext(path))
	if len(ext) > 12 {
		ext = ext[:12]
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	if note := reason + ext; !p.unsupported[note] && len(p.unsupported) < 64 {
		p.unsupported[note] = true
		log.Printf("thumbnail unsupported reason=%s ext=%q", reason, ext)
	}
}

func validPoster(data []byte) bool {
	if len(data) == 0 || len(data) > posterMaxBytes {
		return false
	}
	shape, err := jpeg.DecodeConfig(bytes.NewReader(data))
	return err == nil && shape.Width > 0 && shape.Height > 0 && shape.Width <= 320 && shape.Height <= 320
}

// One queued cover and every reason it is still wanted. A file can be
// on screen, in the window ahead and in a folder listing at once, and the
// strongest live reason decides when it is made: a later, more urgent ask
// moves a cover forward instead of finding it already queued behind the
// folder listing, and a reason that lapses stops holding the queue.
type coverClaim struct {
	job posterJob
	// The screen wants it while a visible tile keeps re-asking (pending covers
	// re-ask every second) and, for a paged client, while its page is shown.
	screenAt    time.Time
	screenSeq   uint64
	screenAsker string
	screenKey   string
	screenEpoch uint64
	// The window ahead wants it while the requester's newest window names it.
	aheadKey   string
	aheadEpoch uint64
	aheadSeq   uint64
	// The folder listing wants it until the requester opens another folder.
	listKey   string
	listEpoch uint64
	listSeq   uint64
}

// One ask for a cover: why, which page, window or listing it belongs to, and
// which device asked for the screen.
type coverAsk struct {
	lane  coverLane
	key   string
	epoch uint64
	asker string
}

// A screen ask lapses once its asker has gone on asking for this long without
// repeating it: the tile was scrolled past. The asker's own asks are the clock,
// because how soon a phone can re-ask depends on its round trip, which has
// been measured at 6-16 s while the node was busy; aging by wall time dropped
// the screen's covers while the phone was still waiting for its answer. A screen ask not repeated for coverScreenMax lapses regardless,
// so a device that went away stops holding the queue.
const (
	coverScreenTTL = 5 * time.Second
	coverScreenMax = 2 * time.Minute
)

// Queued listing covers stop here, leaving the rest of the active bound to
// what clients name.
const coverListingMax = 256

// wantCover records one ask for a queued cover. A screen re-ask keeps
// the cover's place, so a page fills in display order; an ask in a newer ahead
// window or listing takes that one's order. Holds p.mu.
func (p *posterCache) wantCover(c *coverClaim, ask coverAsk, now time.Time) {
	p.coverSeq++
	switch ask.lane {
	case laneScreen:
		if !p.screenLive(c, now) {
			c.screenSeq = p.coverSeq
		}
		c.screenAt, c.screenAsker, c.screenKey, c.screenEpoch = now, ask.asker, ask.key, ask.epoch
		if ask.asker != "" {
			p.screenAsked[ask.asker] = now
		}
	case laneAhead:
		c.aheadKey, c.aheadEpoch, c.aheadSeq = ask.key, ask.epoch, p.coverSeq
	default:
		c.listKey, c.listEpoch, c.listSeq = ask.key, ask.epoch, p.coverSeq
	}
}

func (p *posterCache) currentEpoch(key string, epoch uint64) bool {
	if key == "" {
		return true
	}
	page := p.pages[key]
	return page != nil && page.epoch == epoch
}

func (p *posterCache) screenLive(c *coverClaim, now time.Time) bool {
	if c.screenAt.IsZero() || now.Sub(c.screenAt) >= coverScreenMax || !p.currentEpoch(c.screenKey, c.screenEpoch) {
		return false
	}
	latest := now
	if c.screenAsker != "" {
		latest = p.screenAsked[c.screenAsker]
	}
	return latest.Sub(c.screenAt) < coverScreenTTL
}

// coverRank is the claim's strongest live reason and its place in that lane;
// ok is false when nothing wants the cover any more. Holds p.mu.
func (p *posterCache) coverRank(c *coverClaim, now time.Time) (lane coverLane, seq uint64, ok bool) {
	switch {
	case p.screenLive(c, now):
		return laneScreen, c.screenSeq, true
	case c.aheadKey != "" && p.currentEpoch(c.aheadKey, c.aheadEpoch):
		return laneAhead, c.aheadSeq, true
	case c.listKey != "" && p.currentEpoch(c.listKey, c.listEpoch):
		return laneListing, c.listSeq, true
	}
	return 0, 0, false
}

// pruneCovers drops covers nothing wants any more -- their tile
// scrolled away, their page, window or folder was replaced -- so they are made
// again only when something asks. Holds p.mu.
func (p *posterCache) pruneCovers(now time.Time) {
	for key, c := range p.claims {
		if _, _, ok := p.coverRank(c, now); !ok {
			delete(p.claims, key)
		}
	}
}

func (p *posterCache) wakeWorkers() {
	select {
	case p.wake <- struct{}{}:
	default:
	}
}

// claimCover reports the state of a cover that is not on disk. One already queued
// records this ask, which can move it forward; one neither queued, running nor
// backing off after a failure is queued, built by job only then. This is the one
// entry for every source, so personal files and shared drives share one order.
func (p *posterCache) claimCover(key string, ask coverAsk, job func() posterJob) coverState {
	retryPace := coverRetryPace(ask.lane)
	p.mu.Lock()
	defer p.mu.Unlock()
	now := time.Now()
	if claim := p.claims[key]; claim != nil {
		p.wantCover(claim, ask, now)
		return coverState{status: "pending", retryAfter: retryPace}
	}
	if retry, exists := p.active[key]; exists {
		if retry.IsZero() {
			return coverState{status: "pending", retryAfter: retryPace}
		}
		if now.Before(retry) {
			return coverState{status: "unavailable", retryAfter: int(retry.Sub(now).Seconds()) + 1}
		}
		delete(p.active, key)
	}
	for old, retry := range p.active {
		if !retry.IsZero() && now.After(retry) {
			delete(p.active, old)
		}
	}
	if ask.lane == laneListing && len(p.claims) >= coverListingMax {
		if p.pruneCovers(now); len(p.claims) >= coverListingMax {
			return coverState{status: "pending", retryAfter: retryPace}
		}
	}
	// A full queue says nothing about this file, so it is not "unavailable",
	// which a client takes as this file's answer: ask again shortly.
	if len(p.active)+len(p.claims) >= 1024 {
		return coverState{status: "pending", retryAfter: 10}
	}
	claim := &coverClaim{job: job()}
	p.wantCover(claim, ask, now)
	p.claims[key] = claim
	p.wakeWorkers()
	return coverState{status: "pending", retryAfter: retryPace}
}

// nextCover removes and returns the most urgent queued cover it may start: the
// screen's, in the order first asked; then the newest ahead window's, in its
// order; then the newest folder listing's. A shared-drive cover waits while
// shareFree is false; a personal cover reads IPFS, not the share, so it goes
// ahead. Holds p.mu.
func (p *posterCache) nextCover(now time.Time, shareFree bool) (posterJob, bool) {
	p.pruneCovers(now)
	var best *coverClaim
	bestLane, bestSeq := laneListing+1, uint64(0)
	for _, c := range p.claims {
		if !shareFree && c.job.generate != nil {
			continue
		}
		lane, seq, _ := p.coverRank(c, now)
		if lane < bestLane || lane == bestLane && seq < bestSeq {
			best, bestLane, bestSeq = c, lane, seq
		}
	}
	if best == nil {
		return posterJob{}, false
	}
	delete(p.claims, best.job.key)
	p.active[best.job.key] = time.Time{}
	return best.job, true
}

// Shared-drive covers yield to foreground SMB work. Any operation holds them for a second
// (a folder open's covers start promptly); a read of file bytes holds them for
// three, because a fullscreen original arrives as a sequence of chunks whose
// gaps are shorter than that -- without the longer hold, one cover slots
// between chunks and the stream runs at half speed on a share that serializes
// reads.
const (
	coverYieldWindow = time.Second
	coverStreamYield = 3 * time.Second
)

// A worker chooses its cover only once it may start one -- after the start pace
// -- so it makes what is most urgent now, not what was most urgent when it began
// waiting. While only shared-drive covers are queued and the share is busy, the
// pace also spaces out the checks.
func (p *posterCache) workCovers() {
	for {
		p.mu.Lock()
		waiting := len(p.claims) > 0
		p.mu.Unlock()
		if !waiting {
			<-p.wake
			continue
		}
		paceCoverStart()
		shareFree := foregroundSMBIdle() >= coverYieldWindow && foregroundReadIdle() >= coverStreamYield
		p.mu.Lock()
		job, ok := p.nextCover(time.Now(), shareFree)
		more := len(p.claims) > 0
		p.mu.Unlock()
		if more {
			// The other worker may be asleep on the wake it missed.
			p.wakeWorkers()
		}
		if ok {
			p.run(job)
		}
	}
}

func (p *posterCache) run(job posterJob) {
	started := time.Now()
	// Every read of the job stops at its deadline: a stalled read used to hold
	// this worker for up to its own 60 s after FFmpeg had been killed at 30 s.
	ctx, cancel := context.WithTimeout(context.Background(), coverJobLimit)
	defer cancel()
	job, spent := p.timed(ctx, job)
	var data []byte
	var read int64
	var err error
	source := "ipfs"
	if job.generate != nil {
		source = "network"
		data, read, err = job.generate()
	} else {
		data, read, err = p.generate(job)
	}
	if err == nil {
		if job.save != nil {
			err = job.save(data)
		} else {
			err = p.save(job.key, data)
		}
	}
	p.mu.Lock()
	if err == nil {
		delete(p.active, job.key)
	} else {
		p.active[job.key] = time.Now().Add(5 * time.Minute)
	}
	p.mu.Unlock()
	// No file names, credentials or decoder stderr in the service log. A failure
	// names its reason and the end of its cover key, so repeats of one file show.
	failure := ""
	if err != nil {
		failure = " key=" + job.key[max(0, len(job.key)-12):] + " reason=" + coverFailureReason(err)
	}
	if source == "network" {
		log.Printf("thumbnail source=network ready=%t image=%t source_bytes=%d poster_bytes=%d ms=%d%s", err == nil, job.image, read, len(data), time.Since(started).Milliseconds(), failure)
	} else {
		log.Printf("thumbnail source=ipfs ready=%t image=%t source_bytes=%d poster_bytes=%d ms=%d read_ms=%d%s", err == nil, job.image, read, len(data), time.Since(started).Milliseconds(), time.Duration(spent.Load()).Milliseconds(), failure)
	}
}

// coverFailure is why generate could not make a cover. It is a fixed word, because
// it goes in the service log, which must not carry names or decoder output.
type coverFailure string

func (f coverFailure) Error() string { return "poster unavailable: " + string(f) }

func coverFailureReason(err error) string {
	var failure coverFailure
	if errors.As(err, &failure) {
		return string(failure)
	}
	return "other"
}

// The input limits every FFmpeg and FFprobe run shares.
var coverInputLimits = []string{"-protocol_whitelist", "http,tcp", "-rw_timeout", "5000000", "-probesize", "2097152", "-analyzeduration", "2000000"}

// FFmpeg gets a private, seekable loopback endpoint for one already-authorized
// file. Only requested spans reach it; the phone receives just the JPEG.
// A photo is decoded whole; a video is sampled, and never read past its budget.
func (p *posterCache) generate(job posterJob) ([]byte, int64, error) {
	ctx, cancel := context.WithTimeout(context.Background(), coverJobLimit)
	defer cancel()
	if job.format == "raw" {
		return p.rawThumbnail(job)
	}
	if job.format == "heif" {
		held, err := heldHeifJob(job)
		if err != nil {
			return nil, 0, err
		}
		job = held
	}
	orientation := 1
	if job.image && job.format == "jpeg_pipe" {
		// A camera JPEG usually carries its own small preview in the first 64 KiB. Use it,
		// turned upright, and read nothing more; only a photo without one is decoded whole.
		if prefix, e := job.read(0, min(job.size, 65536)); e == nil {
			var thumb []byte
			orientation, thumb = exifInfo(prefix)
			if out, ok := embeddedThumbnail(thumb, orientation); ok {
				return out, int64(len(prefix)), nil
			}
		}
	}
	// No FFmpeg on this node: a photo still gets its thumbnail from the built-in decoder.
	if job.image && p.ffmpeg == "" {
		return p.goThumbnail(job, orientation)
	}
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return nil, 0, err
	}
	token := "/" + randomID()
	var mu sync.Mutex
	var read int64
	var failure coverFailure
	server := &http.Server{ReadHeaderTimeout: 3 * time.Second, WriteTimeout: 30 * time.Second}
	server.Handler = http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != token || (r.Method != "GET" && r.Method != "HEAD") {
			http.NotFound(w, r)
			return
		}
		start, end, ranged, err := posterRange(r.Header.Get("Range"), job.size)
		if err != nil {
			w.Header().Set("Content-Range", fmt.Sprintf("bytes */%d", job.size))
			w.WriteHeader(http.StatusRequestedRangeNotSatisfiable)
			return
		}
		w.Header().Set("Accept-Ranges", "bytes")
		w.Header().Set("Content-Type", "video/mp4")
		w.Header().Set("Content-Length", strconv.FormatInt(end-start, 10))
		if ranged {
			w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end-1, job.size))
			w.WriteHeader(http.StatusPartialContent)
		}
		if r.Method == "HEAD" {
			return
		}
		for start < end {
			if ctx.Err() != nil || r.Context().Err() != nil {
				return
			}
			mu.Lock()
			if ctx.Err() != nil || r.Context().Err() != nil {
				mu.Unlock()
				return
			}
			count := min(job.chunk(), end-start, job.readBudget()-read)
			if count <= 0 {
				failure = "budget"
				mu.Unlock()
				cancel()
				return
			}
			data, e := job.read(start, count)
			read += int64(len(data))
			if e != nil || len(data) == 0 || int64(len(data)) > count {
				failure = "read"
				mu.Unlock()
				return
			}
			mu.Unlock()
			if _, e = w.Write(data); e != nil {
				return
			}
			if f, ok := w.(http.Flusher); ok {
				f.Flush()
			}
			start += int64(len(data))
		}
	})
	go func() { _ = server.Serve(listener) }()
	defer server.Close()
	output := &posterOutput{}
	input := "http://" + listener.Addr().String() + token
	// A photo has one frame. A video prefers a frame after an opening fade, and
	// very short clips fall back to their first frame, within the same total
	// time and source-byte budgets.
	attempts, maxAlloc, scale, stream, demuxer := []string{"1", "0"}, "67108864", "scale=320:320:force_original_aspect_ratio=decrease", "0:v:0", job.format
	if job.image {
		attempts, maxAlloc = []string{""}, "268435456"
		// EXIF orientation is applied here, not left to the FFmpeg build.
		if job.format == "jpeg_pipe" {
			scale = orientationFilter(orientation) + scale
		}
	}
	if job.format == "heif" {
		demuxer = "mov"
		var index int
		if index, err = p.heifCoverStream(ctx, input); err != nil {
			attempts = nil
			mu.Lock()
			if failure == "" {
				failure = "no_thumbnail"
			}
			mu.Unlock()
		}
		stream = "0:" + strconv.Itoa(index)
	}
	for _, at := range attempts {
		output = &posterOutput{}
		args := append([]string{
			"-nostdin", "-hide_banner", "-loglevel", "error", "-max_alloc", maxAlloc,
			"-threads", "1", "-filter_threads", "1"}, coverInputLimits...)
		if job.image && job.format == "jpeg_pipe" {
			args = append(args, "-noautorotate")
		}
		args = append(args, "-f", demuxer)
		if demuxer == "mov" {
			args = append(args, "-enable_drefs", "0")
		}
		if at != "" {
			args = append(args, "-ss", at)
		}
		args = append(args, "-i", input,
			"-map", stream, "-an", "-sn", "-dn", "-frames:v", "1",
			"-vf", scale, "-threads", "1",
			"-c:v", "mjpeg", "-q:v", "4", "-f", "image2pipe", "pipe:1")
		cmd := exec.CommandContext(ctx, p.ffmpeg, args...)
		cmd.Stdout, cmd.Stderr = output, io.Discard
		err = cmd.Run()
		if (err == nil && validPoster(output.data)) || ctx.Err() != nil {
			break
		}
	}
	timedOut := ctx.Err() == context.DeadlineExceeded
	cancel()
	_ = server.Close()
	// Closing the server cancels handlers; wait for any bounded read to end.
	mu.Lock()
	defer mu.Unlock()
	if job.format == "heif" {
		// Its one real read was the whole file; the rest came from memory.
		read = job.size
	}
	if err != nil || !validPoster(output.data) {
		// FFmpeg could not decode this photo; the built-in decoder may.
		if job.image && goDecodable(job.format) {
			data, more, e := p.goThumbnail(job, orientation)
			return data, read + more, e
		}
		switch {
		case timedOut:
			failure = "timeout"
		case failure == "":
			failure = "decode"
		}
		return nil, read, failure
	}
	return output.data, read, nil
}

// timed binds a personal cover's reads to its deadline, and measures them so the
// log can say how much of a thumbnail's time went to reading the original (reads
// overlap, so this can exceed the total) and how much to decoding.
func (p *posterCache) timed(ctx context.Context, job posterJob) (posterJob, *atomic.Int64) {
	var spent atomic.Int64
	job.read = func(start, count int64) ([]byte, error) {
		began := time.Now()
		defer func() { spent.Add(int64(time.Since(began))) }()
		return p.read(ctx, job.cid, start, count)
	}
	return job, &spent
}

// orientationFilter turns pixels upright for an EXIF orientation, with a
// trailing comma when it adds a filter.
func orientationFilter(orientation int) string {
	return map[int]string{2: "hflip,", 3: "hflip,vflip,", 4: "vflip,", 5: "transpose=0,", 6: "transpose=1,", 7: "transpose=3,", 8: "transpose=2,"}[orientation]
}

func posterRange(header string, size int64) (int64, int64, bool, error) {
	if header == "" {
		return 0, size, false, nil
	}
	if !strings.HasPrefix(header, "bytes=") || strings.Contains(header, ",") {
		return 0, 0, true, fmt.Errorf("invalid range")
	}
	parts := strings.SplitN(strings.TrimPrefix(header, "bytes="), "-", 2)
	if len(parts) != 2 {
		return 0, 0, true, fmt.Errorf("invalid range")
	}
	if parts[0] == "" {
		count, err := strconv.ParseInt(parts[1], 10, 64)
		if err != nil || count <= 0 {
			return 0, 0, true, fmt.Errorf("invalid suffix")
		}
		return max(int64(0), size-count), size, true, nil
	}
	start, err := strconv.ParseInt(parts[0], 10, 64)
	if err != nil || start < 0 || start >= size {
		return 0, 0, true, fmt.Errorf("invalid offset")
	}
	end := size
	if parts[1] != "" {
		last, err := strconv.ParseInt(parts[1], 10, 64)
		if err != nil || last < start {
			return 0, 0, true, fmt.Errorf("invalid end")
		}
		if last < size-1 {
			end = last + 1
		}
	}
	return start, end, true, nil
}

type posterOutput struct{ data []byte }

func (w *posterOutput) Write(data []byte) (int, error) {
	if len(w.data)+len(data) > posterMaxBytes {
		return 0, fmt.Errorf("poster too large")
	}
	w.data = append(w.data, data...)
	return len(data), nil
}

func (p *posterCache) save(key string, data []byte) error {
	if !validPoster(data) {
		return fmt.Errorf("invalid poster")
	}
	if err := os.MkdirAll(p.root, 0700); err != nil {
		return err
	}
	f, err := os.CreateTemp(p.root, ".poster-")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	_, err = f.Write(data)
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	if err := os.Rename(f.Name(), filepath.Join(p.root, key+".jpg")); err != nil {
		return err
	}
	// Listing the directory to check the budget costs a stat per cover: on
	// gen8's FUSE (NTFS) disk, 11,500 covers took 1.6-1.8 s. A network cover
	// is saved under the service lock, so listing after every save held every
	// household request for most of each second while covers were being
	// made. The directory is listed once, then only when the running total
	// passes the budget. A replaced or forgotten cover leaves the total high,
	// which only makes the next listing (and its exact recount) come sooner.
	p.diskMu.Lock()
	defer p.diskMu.Unlock()
	p.diskBytes += int64(len(data))
	if !p.diskCounted || p.diskBytes > posterDiskBudget {
		p.diskBytes, p.diskCounted = p.prune(), true
	}
	return nil
}

// prune evicts the least recently used covers once the directory is over its
// budget and returns the bytes it holds afterwards.
func (p *posterCache) prune() int64 {
	entries, _ := os.ReadDir(p.root)
	var files []os.FileInfo
	var total int64
	for _, entry := range entries {
		if entry.IsDir() || !strings.HasSuffix(entry.Name(), ".jpg") {
			continue
		}
		if info, err := entry.Info(); err == nil {
			files = append(files, info)
			total += info.Size()
		}
	}
	if total <= posterDiskBudget {
		return total
	}
	sort.Slice(files, func(i, j int) bool { return files[i].ModTime().Before(files[j].ModTime()) })
	for _, file := range files {
		if total <= posterDiskBudget*7/8 {
			break
		}
		if os.Remove(filepath.Join(p.root, file.Name())) == nil {
			total -= file.Size()
		}
	}
	return total
}

// thumbnailBatchMax bounds one request. Every request from a phone passes through Leither's
// interpreter one at a time, so a screenful — or, for a paged client, a whole page
// in its own display order — travels as one request, not one per file.
const thumbnailBatchMax = 128

// thumbnailReplyBudget bounds the ready-cover bytes one answer carries, so the
// household envelope's size limit holds even when every cover asked for is
// already made. Past it the rest answer pending; one retry picks them up.
const thumbnailReplyBudget = 8 << 20

type thumbnailRequest struct {
	Path      string `json:"path"`
	ContentID string `json:"content_id"`
	Version   string `json:"version"`
}

func parseThumbnailRequests(text string) ([]thumbnailRequest, error) {
	var items []thumbnailRequest
	if json.Unmarshal([]byte(text), &items) != nil || len(items) == 0 || len(items) > thumbnailBatchMax {
		return nil, errors.New("invalid thumbnail request")
	}
	return items, nil
}

// userCoverAsker is whose repeated asks keep a personal cover wanted. The catalog
// layer knows the user, not the device, so two devices of one user browsing at
// once share this clock; a cover that lapses on it is queued again by its next ask.
func userCoverAsker(u *user) string { return "user\x00" + u.ID }

// thumbnailBatch answers several personal files at once, each exactly as video_poster would,
// in the order asked. A file that cannot be found answers "unavailable"; it never fails the rest.
func (rt *runtime) thumbnailBatch(u *user, area string, v map[string]string) (map[string]any, error) {
	items, err := parseThumbnailRequests(v["items"])
	if err != nil {
		return nil, err
	}
	results := make([]map[string]any, len(items))
	sent := 0
	for i, item := range items {
		results[i] = map[string]any{"path": item.Path, "status": "unavailable", "retry_after": 300}
		var o catalogObject
		if err := rt.readCatalog(u, func(ix *catalogIndex) error {
			var e error
			if o, e = catalogResolve(ix, area, item.Path); e != nil || o.Kind == "folder" {
				return errors.New("lifedrive.file.not_found")
			}
			return nil
		}); err != nil || (item.ContentID != "" && o.CID != item.ContentID) {
			continue
		}
		reply, err := rt.videoPoster(u, userCoverAsker(u), item.Path, o.CID, o.Size)
		if err != nil {
			continue
		}
		if bytes, ok := reply["bytes"].([]byte); ok {
			if size := (len(bytes)+2)/3*4 + 64; sent+size > thumbnailReplyBudget {
				reply = map[string]any{"status": "pending", "retry_after": 3}
			} else {
				sent += size
			}
		}
		for key, value := range reply {
			results[i][key] = value
		}
	}
	return map[string]any{"thumbnails": results}, nil
}
