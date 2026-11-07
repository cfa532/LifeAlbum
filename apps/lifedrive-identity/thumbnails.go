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
// (thumbnails_raw.go). Empty means no thumbnail can be made here: the client
// falls back to its own decoder, which is the only path for formats such as HEIC.
func thumbnailFormat(path string) (format string, image bool) {
	switch strings.ToLower(filepath.Ext(path)) {
	case ".mov", ".mp4", ".m4v":
		return "mov", false
	case ".mkv", ".webm":
		return "matroska", false
	case ".avi":
		return "avi", false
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
	// A named page's jobs carry its epoch; the worker drops them if that page
	// was replaced while they waited. Empty epoch key never goes stale.
	epochKey string
	epoch    uint64
	// read overrides the cache's content reader, for sources that are not IPFS.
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
	mu           sync.Mutex
	root, ffmpeg string
	jobs         chan posterJob
	// Network covers a client named for what it shows go first; the warm lane
	// holds what a client asked for one viewport or page ahead; the listing
	// lane holds the server's own folder-order prefetch, behind both.
	requested chan posterJob
	warmed    chan posterJob
	listing   chan posterJob
	// Zero means queued/running; a future time backs off failed generation.
	active map[string]time.Time
	// The newest page each requester asked for, so an outdated page's queued
	// covers are dropped instead of delaying the page now on screen.
	pages map[string]*coverPage
	read  func(cid string, start, count int64) ([]byte, error)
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

// thumbnails is the one cache every source shares. Its directory keeps the name
// it had when it held only video posters, so existing posters stay valid.
// The network lanes are deep because one request can warm a whole page of
// covers; the personal-file queue only ever holds what a client named.
func (rt *runtime) thumbnails() *posterCache {
	rt.postersOnce.Do(func() {
		ffmpeg, _ := exec.LookPath("ffmpeg")
		p := &posterCache{root: filepath.Join(rt.cfg.StateDir, "video-posters-v1"), ffmpeg: ffmpeg,
			jobs: make(chan posterJob, 32), requested: make(chan posterJob, 256), warmed: make(chan posterJob, 256),
			listing: make(chan posterJob, 256), active: map[string]time.Time{}, pages: map[string]*coverPage{}, read: rt.readContent}
		rt.posters = p
		go p.work(p.jobs)
		for i := 0; i < networkCoverWorkers; i++ {
			go p.workNetwork()
		}
	})
	return rt.posters
}

// Cover workers draining the network lanes. A RAW cover costs the node a
// second or three of mostly serialized share access: measured on gen8, one
// worker ran jobs in 1.1 s, four in 2.8 s each and six in 4.5 s each, with
// fullscreen reads slowing alongside -- the share, not the node's CPU, is the
// limit, and extra workers only crowd the foreground. Two keep a cover
// decoding while another reads, without that crowd.
const networkCoverWorkers = 2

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
// access. A format this node cannot decode answers "unsupported" and the client
// uses its own decoder.
func (rt *runtime) videoPoster(u *user, path, cid string, size int64) (map[string]any, error) {
	format, image := thumbnailFormat(path)
	if format == "" || (image && size > posterImageBudget) {
		return map[string]any{"status": "unsupported", "retry_after": 300}, nil
	}
	if size <= 0 || !validSharedCID(cid) {
		return nil, fmt.Errorf("lifedrive.file.not_found")
	}
	p := rt.thumbnails()
	key := digest(u.ID + "\x00" + cid)
	answer := map[string]any{"content_id": cid, "status": "pending", "retry_after": 3}
	if data, ok := p.cached(key); ok {
		reply := thumbnailReply(data)
		reply["content_id"] = cid
		return reply, nil
	}
	if !p.canMake(format, image) {
		answer["status"], answer["retry_after"] = "unavailable", 300
		return answer, nil
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	if retry, exists := p.active[key]; exists {
		if retry.IsZero() {
			return answer, nil
		}
		if time.Now().Before(retry) {
			answer["status"], answer["retry_after"] = "unavailable", int(time.Until(retry).Seconds())+1
			return answer, nil
		}
	}
	for k, retry := range p.active {
		if !retry.IsZero() && time.Now().After(retry) {
			delete(p.active, k)
		}
	}
	if len(p.active) >= 1024 {
		answer["status"], answer["retry_after"] = "unavailable", 60
		return answer, nil
	}
	select {
	case p.jobs <- posterJob{key: key, cid: cid, format: format, size: size, image: image}:
		p.active[key] = time.Time{}
	default:
		answer["retry_after"] = 10
	}
	return answer, nil
}

func validPoster(data []byte) bool {
	if len(data) == 0 || len(data) > posterMaxBytes {
		return false
	}
	shape, err := jpeg.DecodeConfig(bytes.NewReader(data))
	return err == nil && shape.Width > 0 && shape.Height > 0 && shape.Width <= 320 && shape.Height <= 320
}

func (p *posterCache) work(jobs <-chan posterJob) {
	for job := range jobs {
		p.run(job)
	}
}

// A network worker takes covers in priority order: what a client named for
// the screen it shows, then what it asked for one viewport ahead, then the
// server's folder-order prefetch. A job whose page was replaced while it
// waited is dropped: the requester has moved on, and that cover regenerates
// the next time its page is shown.
//
// Covers yield to foreground SMB work. Any operation holds them for a second
// (a folder open's covers start promptly); a read of file bytes holds them for
// three, because a fullscreen original arrives as a sequence of chunks whose
// gaps are shorter than that -- without the longer hold, one cover slots
// between chunks and the stream runs at half speed on a share that serializes
// reads.
const (
	coverYieldWindow = time.Second
	coverStreamYield = 3 * time.Second
)

func (p *posterCache) workNetwork() {
	for {
		var job posterJob
		// Try the screen lane first so it always outranks the others, then
		// block on every lane: a job arriving in a higher lane must wake a
		// waiting worker, not only one watching the lanes it fell behind.
		select {
		case job = <-p.requested:
		default:
			select {
			case job = <-p.requested:
			case job = <-p.warmed:
			case job = <-p.listing:
			}
		}
		p.mu.Lock()
		stale := job.epochKey != "" && (p.pages[job.epochKey] == nil || p.pages[job.epochKey].epoch != job.epoch)
		if stale {
			delete(p.active, job.key)
		}
		p.mu.Unlock()
		if stale {
			continue
		}
		for foregroundSMBIdle() < coverYieldWindow || foregroundReadIdle() < coverStreamYield {
			time.Sleep(200 * time.Millisecond)
		}
		paceCoverStart()
		p.run(job)
	}
}

func (p *posterCache) run(job posterJob) {
	started := time.Now()
	job, spent := p.timed(job)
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
	// No file names, credentials or decoder stderr in the service log.
	if source == "network" {
		log.Printf("thumbnail source=network ready=%t image=%t source_bytes=%d poster_bytes=%d ms=%d", err == nil, job.image, read, len(data), time.Since(started).Milliseconds())
	} else {
		log.Printf("thumbnail source=ipfs ready=%t image=%t source_bytes=%d poster_bytes=%d ms=%d read_ms=%d", err == nil, job.image, read, len(data), time.Since(started).Milliseconds(), time.Duration(spent.Load()).Milliseconds())
	}
}

// FFmpeg gets a private, seekable loopback endpoint for one already-authorized
// file. Only requested spans reach it; the phone receives just the JPEG.
// A photo is decoded whole; a video is sampled, and never read past its budget.
func (p *posterCache) generate(job posterJob) ([]byte, int64, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	if job.format == "raw" {
		return p.rawThumbnail(job)
	}
	orientation := 1
	if job.image && job.format == "jpeg_pipe" {
		// A camera JPEG usually carries its own small preview in the first 64 KiB. Use it,
		// turned upright, and read nothing more; only a photo without one is decoded whole.
		if prefix, e := p.readJob(job, 0, min(job.size, 65536)); e == nil {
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
				mu.Unlock()
				cancel()
				return
			}
			var data []byte
			var e error
			if job.read != nil {
				data, e = job.read(start, count)
			} else {
				data, e = p.read(job.cid, start, count)
			}
			read += int64(len(data))
			mu.Unlock()
			if e != nil || len(data) == 0 || int64(len(data)) > count {
				return
			}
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
	var output *posterOutput
	// A photo has one frame. A video prefers a frame after an opening fade, and
	// very short clips fall back to their first frame, within the same total
	// time and source-byte budgets.
	attempts, maxAlloc, scale := []string{"1", "0"}, "67108864", "scale=320:320:force_original_aspect_ratio=decrease"
	if job.image {
		attempts, maxAlloc = []string{""}, "268435456"
		// EXIF orientation is applied here, not left to the FFmpeg build.
		if job.format == "jpeg_pipe" {
			scale = orientationFilter(orientation) + scale
		}
	}
	for _, at := range attempts {
		output = &posterOutput{}
		args := []string{
			"-nostdin", "-hide_banner", "-loglevel", "error", "-max_alloc", maxAlloc,
			"-threads", "1", "-filter_threads", "1", "-protocol_whitelist", "http,tcp",
			"-rw_timeout", "5000000", "-probesize", "2097152", "-analyzeduration", "2000000"}
		if job.image && job.format == "jpeg_pipe" {
			args = append(args, "-noautorotate")
		}
		args = append(args, "-f", job.format)
		if job.format == "mov" {
			args = append(args, "-enable_drefs", "0")
		}
		if at != "" {
			args = append(args, "-ss", at)
		}
		args = append(args, "-i", "http://"+listener.Addr().String()+token,
			"-map", "0:v:0", "-an", "-sn", "-dn", "-frames:v", "1",
			"-vf", scale, "-threads", "1",
			"-c:v", "mjpeg", "-q:v", "4", "-f", "image2pipe", "pipe:1")
		cmd := exec.CommandContext(ctx, p.ffmpeg, args...)
		cmd.Stdout, cmd.Stderr = output, io.Discard
		err = cmd.Run()
		if (err == nil && validPoster(output.data)) || ctx.Err() != nil {
			break
		}
	}
	cancel()
	_ = server.Close()
	// Closing the server cancels handlers; wait for any bounded read to end.
	mu.Lock()
	defer mu.Unlock()
	if err != nil || !validPoster(output.data) {
		// FFmpeg could not decode this photo; the built-in decoder may.
		if job.image && goDecodable(job.format) {
			data, more, e := p.goThumbnail(job, orientation)
			return data, read + more, e
		}
		return nil, read, fmt.Errorf("poster unavailable")
	}
	return output.data, read, nil
}

// timed wraps a job's reads so the log can say how much of a thumbnail's time went to reading
// the original (reads overlap, so this can exceed the total) and how much to decoding.
func (p *posterCache) timed(job posterJob) (posterJob, *atomic.Int64) {
	var spent atomic.Int64
	inner := job.read
	job.read = func(start, count int64) ([]byte, error) {
		began := time.Now()
		defer func() { spent.Add(int64(time.Since(began))) }()
		if inner != nil {
			return inner(start, count)
		}
		return p.read(job.cid, start, count)
	}
	return job, &spent
}

func (p *posterCache) readJob(job posterJob, start, count int64) ([]byte, error) {
	if job.read != nil {
		return job.read(start, count)
	}
	return p.read(job.cid, start, count)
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
	p.prune()
	return nil
}

func (p *posterCache) prune() {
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
		return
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
		reply, err := rt.videoPoster(u, item.Path, o.CID, o.Size)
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
