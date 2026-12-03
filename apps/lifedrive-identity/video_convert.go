package main

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

// Converting a Files video that phones and browsers cannot play (WMV, AVI, FLV)
// into an H.264/AAC MP4 beside it, run by the node with its own FFmpeg. The
// client orders it once and may go away; the MP4 appears in the same folder
// when it is saved. Jobs live in memory only, like network folder copies: a
// restarted node drops an unfinished conversion and its partial output.

// The demuxer is chosen from the extension, never probed, so a playlist or
// another input protocol cannot pass itself off as a video.
var convertDemuxers = map[string]string{".wmv": "asf", ".avi": "avi", ".flv": "flv"}

type convertJob struct {
	ID          string
	OperationID string // the client's order, so a repeat finds this job
	UserID      string
	DeviceID    string
	Generation  uint64
	Source      string
	CID         string
	Demuxer     string
	Parent      string // the MP4's folder and name
	Name        string
	Started     int64
	State       string // queued, converting, saving, complete, failed
	Error       string
	Progress    float64 // share of the video converted, when its length is known
}

func (j *convertJob) report() map[string]any {
	return map[string]any{"job_id": j.ID, "state": j.State, "error": j.Error, "progress": j.Progress,
		"name": j.Name, "destination": joinPath(j.Parent, j.Name)}
}

func (s *service) convertDir() string { return filepath.Join(s.runtime.cfg.StateDir, "converting") }

func (j *convertJob) running() bool {
	return j.State == "queued" || j.State == "converting" || j.State == "saving"
}

// The reply is immediate. Everything the person can fix in the app -- a format
// the node cannot convert, a missing FFmpeg, a name already taken -- is refused
// here, before any work starts. The caller holds s.mu.
func (s *service) convertVideo(u *user, d *device, r request) (any, error) {
	v := r.Values
	source := v["path"]
	if source == "" || !strings.HasPrefix(source, "/") {
		return nil, errors.New("lifedrive.file.not_found")
	}
	demuxer := convertDemuxers[strings.ToLower(filepath.Ext(source))]
	if demuxer == "" {
		return nil, errors.New("This video format cannot be converted.")
	}
	if id := v["operation_id"]; id != "" {
		for _, job := range s.convertJobs {
			if job.UserID != u.ID || job.OperationID != id {
				continue
			}
			if job.Source != source {
				return nil, errors.New("operation ID reused with different input")
			}
			return job.report(), nil
		}
	}
	// A second order for a video that is already converting (a double click,
	// or the web and a phone) watches that conversion instead of saving the
	// MP4 twice, as a repeated folder-copy order does.
	for _, job := range s.convertJobs {
		if job.UserID == u.ID && job.Source == source && job.running() {
			return job.report(), nil
		}
	}
	if _, err := exec.LookPath("ffmpeg"); err != nil {
		return nil, errors.New("Install FFmpeg on your node to convert videos.")
	}
	base := baseName(source)
	name := strings.TrimSuffix(base, filepath.Ext(base)) + ".mp4"
	parent := parentPath(source)
	if cleanName(name) != name {
		return nil, errors.New("invalid file name")
	}
	if err := s.ensureCatalog(u); err != nil {
		return nil, err
	}
	// The handler arrives with mu held; the catalog is read with it released,
	// as the request path does.
	owner := *u
	owner.Devices = nil
	var object catalogObject
	clash := false
	s.mu.Unlock()
	err := s.runtime.readCatalog(&owner, func(ix *catalogIndex) error {
		o, e := catalogResolve(ix, "files", source)
		if e != nil || o.Kind == "folder" {
			return errors.New("lifedrive.file.not_found")
		}
		object = o
		_, e = catalogResolve(ix, "files", joinPath(parent, name))
		clash = e == nil
		return nil
	})
	s.mu.Lock()
	if err != nil {
		return nil, err
	}
	if s.fatal || u.State != "active" || !active(d) {
		return nil, errors.New("device access revoked")
	}
	if !validSharedCID(object.CID) || object.Size <= 0 {
		return nil, errors.New("This video is still being saved on your node. Try again in a moment.")
	}
	if clash {
		return nil, fmt.Errorf("%s already exists in this folder.", name)
	}
	waiting := 0
	for _, job := range s.convertJobs {
		if job.UserID == u.ID && job.running() {
			waiting++
		}
	}
	if waiting >= 4 {
		return nil, errors.New("Four videos are already converting on your node. Try again when one finishes.")
	}
	if s.convertJobs == nil {
		// No conversion of this run exists yet, so anything left in the work
		// directory is a previous run's partial output.
		_ = os.RemoveAll(s.convertDir())
		s.convertJobs = map[string]*convertJob{}
		s.convertSlot = make(chan struct{}, 1)
	}
	job := &convertJob{ID: randomID(), OperationID: v["operation_id"], UserID: u.ID, DeviceID: d.ID, Generation: u.ContentGeneration,
		Source: source, CID: object.CID, Demuxer: demuxer, Parent: parent, Name: name, Started: now(), State: "queued"}
	s.convertJobs[job.ID] = job
	log.Printf("convert job %s submitted (%s, %d bytes)", job.ID[:8], demuxer, object.Size)
	go s.runConvertJob(job)
	return job.report(), nil
}

// Watching is optional: the job runs either way.
func (s *service) convertVideoStatus(u *user, d *device, r request) (any, error) {
	job := s.convertJobs[r.Values["id"]]
	if job == nil || job.UserID != u.ID {
		return nil, errors.New("This conversion is no longer running on the node.")
	}
	return job.report(), nil
}

// The caller is the job's goroutine, which owns no locks.
func (s *service) runConvertJob(job *convertJob) {
	// One conversion at a time: it uses every core FFmpeg is given, and the
	// node still serves everyone else.
	s.convertSlot <- struct{}{}
	defer func() { <-s.convertSlot }()
	output := filepath.Join(s.convertDir(), job.ID+".mp4")
	err := s.transcode(job, output)
	if err == nil {
		err = s.saveConverted(job, output)
	}
	_ = os.Remove(output)
	s.mu.Lock()
	defer s.mu.Unlock()
	if err != nil {
		job.State, job.Error = "failed", err.Error()
		log.Printf("convert job %s failed: %s", job.ID[:8], job.Error)
	} else {
		job.State, job.Progress = "complete", 1
		log.Printf("convert job %s complete", job.ID[:8])
	}
	s.trimConvertJobs(job.UserID)
}

// FFmpeg reads the original by its content ID from Leither's loopback gateway,
// with byte ranges, so seeking works and no copy of the source is made.
func (s *service) transcode(job *convertJob, output string) error {
	if u, d := s.convertDevice(job); u == nil || d == nil {
		return errors.New("device access revoked or not enrolled")
	}
	ffmpeg, err := exec.LookPath("ffmpeg")
	if err != nil {
		return errors.New("Install FFmpeg on your node to convert videos.")
	}
	origin, err := s.runtime.localTransport().endpoint(context.Background())
	if err != nil {
		return err
	}
	if err := os.MkdirAll(s.convertDir(), 0700); err != nil {
		return err
	}
	input := strings.TrimRight(origin.String(), "/") + "/ipfs/" + job.CID
	duration := s.probeDuration(job, input)
	s.mu.Lock()
	job.State = "converting"
	s.mu.Unlock()
	args := []string{"-nostdin", "-hide_banner", "-loglevel", "error", "-protocol_whitelist", "http,tcp",
		"-f", job.Demuxer, "-i", input,
		"-map", "0:v:0", "-map", "0:a:0?", "-sn", "-dn",
		// H.264 in 4:2:0 needs even dimensions to play everywhere.
		"-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2,format=yuv420p",
		"-c:v", "libx264", "-preset", "veryfast", "-crf", "23",
		"-c:a", "aac", "-b:a", "160k", "-ac", "2",
		"-max_muxing_queue_size", "1024", "-movflags", "+faststart",
		"-progress", "pipe:1", "-nostats", "-y", "-f", "mp4", output}
	cmd := exec.Command(ffmpeg, args...)
	// Below the node's own work: Leither and the apps' requests come first.
	if nice, e := exec.LookPath("nice"); e == nil {
		cmd = exec.Command(nice, append([]string{"-n", "10", ffmpeg}, args...)...)
	}
	stderr := &tailWriter{limit: 2048}
	cmd.Stderr = stderr
	progress, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	if err := cmd.Start(); err != nil {
		return err
	}
	lines := bufio.NewScanner(progress)
	for lines.Scan() {
		key, value, _ := strings.Cut(lines.Text(), "=")
		if key != "out_time_us" || duration <= 0 {
			continue
		}
		if done, e := strconv.ParseInt(value, 10, 64); e == nil && done > 0 {
			s.mu.Lock()
			job.Progress = min(0.99, float64(done)/1e6/duration)
			s.mu.Unlock()
		}
	}
	if err := cmd.Wait(); err != nil {
		log.Printf("convert job %s: ffmpeg %v: %s", job.ID[:8], err, strings.TrimSpace(string(stderr.data)))
		return errors.New("Your node could not convert this video.")
	}
	return nil
}

// probeDuration lets the job report progress; without it the conversion still
// runs and the client shows activity instead of a share.
func (s *service) probeDuration(job *convertJob, input string) float64 {
	ffprobe, err := exec.LookPath("ffprobe")
	if err != nil {
		return 0
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	out, err := exec.CommandContext(ctx, ffprobe, "-v", "error", "-protocol_whitelist", "http,tcp", "-f", job.Demuxer,
		"-show_entries", "format=duration", "-of", "default=noprint_wrappers=1:nokey=1", input).Output()
	if err != nil {
		return 0
	}
	seconds, err := strconv.ParseFloat(strings.TrimSpace(string(out)), 64)
	if err != nil || seconds <= 0 {
		return 0
	}
	return seconds
}

// The MP4 enters Files the way a network import does: as a staged upload the
// node accepts, which the catalog worker then imports and commits.
func (s *service) saveConverted(job *convertJob, output string) error {
	file, err := os.Open(output)
	if err != nil {
		return err
	}
	stat, err := file.Stat()
	if err == nil {
		err = file.Sync()
	}
	_ = file.Close()
	if err != nil {
		return err
	}
	s.mu.Lock()
	job.State = "saving"
	u, d := s.convertDeviceLocked(job)
	if u == nil || d == nil {
		s.mu.Unlock()
		return errors.New("device access revoked or not enrolled")
	}
	if u.ContentGeneration != job.Generation {
		s.mu.Unlock()
		return errors.New("The drive changed while the video was converting.")
	}
	begin, err := s.stagedUpload(u, d, "files", request{Op: "upload_begin", Values: map[string]string{
		"name": job.Name, "size": strconv.FormatInt(stat.Size(), 10), "parent_path": job.Parent, "upload_token": "convert:" + job.ID}})
	if err != nil {
		s.mu.Unlock()
		return err
	}
	reply, _ := begin.(map[string]any)
	id := str(reply, "upload_id")
	a, ok := s.uploads[id]
	if !ok || a.Size != stat.Size() || a.Accepted {
		s.mu.Unlock()
		return errors.New("The converted video could not be saved.")
	}
	if err := os.Rename(output, s.runtime.stagedPath(id)); err != nil {
		s.mu.Unlock()
		return err
	}
	a.Offset = a.Size
	if err := s.acceptStagedUpload(id, &a, nil); err != nil {
		s.mu.Unlock()
		return err
	}
	s.uploads[id] = a
	if err := s.saveUploads(); err != nil {
		s.mu.Unlock()
		return err
	}
	s.wakeCommits()
	s.mu.Unlock()
	// An accepted file waits for the catalog worker, which needs the lock this
	// loop would otherwise hold: poll it gently, as a network import does.
	for {
		time.Sleep(time.Second)
		s.mu.Lock()
		a, ok := s.uploads[id]
		s.mu.Unlock()
		switch {
		case !ok || a.Complete: // a verified backup may already have retired it
			return nil
		case a.Failed != "":
			return errors.New(a.Failed)
		}
	}
}

// Re-resolve the user and device on every step: pointers captured at the order
// would go stale under state changes the job did not see.
func (s *service) convertDevice(job *convertJob) (*user, *device) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.convertDeviceLocked(job)
}

func (s *service) convertDeviceLocked(job *convertJob) (*user, *device) {
	u := s.state.Users[job.UserID]
	if u == nil || u.State != "active" {
		return nil, nil
	}
	d := u.Devices[job.DeviceID]
	if d == nil || !active(d) {
		return nil, nil
	}
	return u, d
}

// Finished jobs linger only so a reopened client can see how they ended.
func (s *service) trimConvertJobs(userID string) {
	var finished []*convertJob
	for _, job := range s.convertJobs {
		if job.UserID == userID && (job.State == "complete" || job.State == "failed") {
			finished = append(finished, job)
		}
	}
	sort.Slice(finished, func(i, j int) bool { return finished[i].Started < finished[j].Started })
	for len(finished) > 8 {
		delete(s.convertJobs, finished[0].ID)
		finished = finished[1:]
	}
}

// tailWriter keeps the end of FFmpeg's error output for the log.
type tailWriter struct {
	data  []byte
	limit int
}

func (w *tailWriter) Write(p []byte) (int, error) {
	w.data = append(w.data, p...)
	if len(w.data) > w.limit {
		w.data = w.data[len(w.data)-w.limit:]
	}
	return len(p), nil
}
