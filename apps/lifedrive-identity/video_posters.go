package main

// Posters are disposable private derivatives on this node. Every read still
// resolves the caller's current drive path; knowing a content ID grants no
// access. Generation runs outside household_request and never calls RunMApp.
import (
	"bytes"
	"context"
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
	"time"

	"github.com/hprose/hprose-golang/v3/rpc/core"
)

const (
	posterMaxBytes   = 128 * 1024
	posterReadBudget = 32 * 1024 * 1024
	posterDiskBudget = 256 * 1024 * 1024
)

type posterJob struct {
	key, handle, format string
	size                int64
}

type posterCache struct {
	mu           sync.Mutex
	root, ffmpeg string
	jobs         chan posterJob
	// Zero means queued/running; a future time backs off failed generation.
	active map[string]time.Time
	rpc    leitherRPC
}

func (rt *runtime) videoPoster(sid string, u *user, values map[string]string) (map[string]any, error) {
	path, err := objectPath(values)
	if err != nil {
		return nil, fmt.Errorf("lifedrive.file.not_found")
	}
	// Select a container demuxer explicitly rather than accepting playlists or
	// arbitrary input protocols disguised as videos.
	ext := strings.ToLower(filepath.Ext(path))
	format := map[string]string{".mov": "mov", ".mp4": "mov", ".m4v": "mov",
		".mkv": "matroska", ".webm": "matroska", ".avi": "avi"}[ext]
	if format == "" {
		return map[string]any{"status": "unsupported", "retry_after": 300}, nil
	}
	handle, err := rt.rpc.MMOpenUrl(sid, mimeiURL(u.DriveMID, "last", path))
	if err != nil {
		return nil, fmt.Errorf("lifedrive.file.not_found")
	}
	owned := true
	defer func() {
		if owned {
			_ = rt.rpc.MMClose(handle)
		}
	}()
	stat, err := rt.rpc.MFStat(handle)
	if err != nil {
		return nil, fmt.Errorf("lifedrive.file.not_found")
	}
	record, _ := normalize(stat).(map[string]any)
	cid := str(record, "fID")
	if cid == "" || (values["content_id"] != "" && cid != values["content_id"]) {
		return nil, fmt.Errorf("lifedrive.file.content_changed")
	}
	size, err := rt.rpc.MFGetSize(handle)
	if err != nil || size <= 0 {
		return nil, fmt.Errorf("lifedrive.file.not_found")
	}
	rt.postersOnce.Do(func() {
		ffmpeg, _ := exec.LookPath("ffmpeg")
		p := &posterCache{root: filepath.Join(rt.cfg.StateDir, "video-posters-v1"), ffmpeg: ffmpeg,
			jobs: make(chan posterJob, 32), active: map[string]time.Time{}}
		// A slow background read cannot hold a worker for the normal 45s timeout.
		client := core.NewClient(strings.TrimRight(rt.cfg.Upstream, "/") + "/webapi/")
		client.Timeout = 5 * time.Second
		client.UseService(&p.rpc)
		rt.posters = p
		go p.work()
	})
	p := rt.posters
	key := digest(u.DriveMID + "\x00" + cid)
	answer := map[string]any{"content_id": cid, "status": "pending", "retry_after": 3}
	if data, err := os.ReadFile(filepath.Join(p.root, key+".jpg")); err == nil && validPoster(data) {
		answer["status"], answer["bytes"], answer["media_type"] = "ready", data, "image/jpeg"
		_ = os.Chtimes(filepath.Join(p.root, key+".jpg"), time.Now(), time.Now())
		return answer, nil
	}
	if p.ffmpeg == "" {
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
	case p.jobs <- posterJob{key: key, handle: handle, format: format, size: size}:
		p.active[key] = time.Time{}
		owned = false // Worker closes the same immutable read handle.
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

func (p *posterCache) work() {
	for job := range p.jobs {
		data, read, err := p.generate(job)
		_ = p.rpc.MMClose(job.handle)
		if err == nil {
			err = p.save(job.key, data)
		}
		p.mu.Lock()
		if err == nil {
			delete(p.active, job.key)
		} else {
			p.active[job.key] = time.Now().Add(5 * time.Minute)
		}
		p.mu.Unlock()
		// No file names, credentials or decoder stderr in the service log.
		log.Printf("video poster ready=%t source_bytes=%d poster_bytes=%d", err == nil, read, len(data))
	}
}

// FFmpeg gets a private, seekable loopback endpoint for one already-authorized
// handle. Only requested spans reach it; the phone receives just the JPEG.
func (p *posterCache) generate(job posterJob) ([]byte, int64, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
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
			count := min(int64(64*1024), end-start, posterReadBudget-read)
			if count <= 0 {
				mu.Unlock()
				cancel()
				return
			}
			data, e := p.rpc.MFGetData(job.handle, start, int(count))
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
	// Prefer a frame after an opening fade. Very short clips fall back to
	// their first frame, within the same total time and source-byte budgets.
	for _, at := range []string{"1", "0"} {
		output = &posterOutput{}
		args := []string{
			"-nostdin", "-hide_banner", "-loglevel", "error", "-max_alloc", "67108864",
			"-threads", "1", "-filter_threads", "1", "-protocol_whitelist", "http,tcp",
			"-rw_timeout", "5000000", "-probesize", "2097152", "-analyzeduration", "2000000",
			"-f", job.format}
		if job.format == "mov" {
			args = append(args, "-enable_drefs", "0")
		}
		args = append(args, "-ss", at, "-i", "http://"+listener.Addr().String()+token,
			"-map", "0:v:0", "-an", "-sn", "-dn", "-frames:v", "1",
			"-vf", "scale=320:320:force_original_aspect_ratio=decrease", "-threads", "1",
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
	// Closing the server cancels handlers; wait for any bounded RPC read before
	// returning the handle to the worker for closing.
	mu.Lock()
	defer mu.Unlock()
	if err != nil || !validPoster(output.data) {
		return nil, read, fmt.Errorf("poster unavailable")
	}
	return output.data, read, nil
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
