package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"log"
	"mime"
	"net/http"
	"os"
	"path"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/hirochachacha/go-smb2"
)

const (
	// A ticket is for one selected file or folder. It can be used to start for five minutes after it is
	// issued, and afterwards for 24 hours after its last request, which is what lets a download that
	// broke off continue. Every request, and every chunk, still checks the share. Past
	// maxNetworkDownloads tickets, issuing another evicts the idle one that was used least recently.
	networkDownloadStartSeconds  = 300
	networkDownloadResumeSeconds = 24 * 3600
	maxNetworkDownloads          = 16
	// Concurrent streams of one Files or Backups download (drive_downloads.go).
	maxNetworkDownloadStreams = 3
	// SMB sessions open for share-link download streams, across every ticket,
	// divided among the visitors downloading (admitDownloadStream).
	maxNetworkDownloadSessions = 8
)

// Tickets are transient capabilities, scoped to one selected path. Neither an
// SMB credential nor the share's password digest is put into a download URL.
type networkDownload struct {
	values   map[string]string
	owner    *networkDownloadOwner // set when the drive's owner asked, not a share's visitor
	full     string                // the selected path on the drive
	name     string                // the file's name, or the folder's with ".zip"
	folder   bool
	size     int64 // of a file
	version  string
	modified time.Time
	expires  int64 // guarded by service.mu
	streams  int   // guarded by service.mu
	stopped  int64 // when the last stream ended; guarded by service.mu

	// How far the stream has got, for the Transfers page (networkDownloadStatus).
	// sent is the position in the file or ZIP the latest stream has written up to,
	// so a resumed download continues from where it resumed.
	sent, total   atomic.Int64
	started, done atomic.Bool

	planMu sync.Mutex
	plan   *zipPlan // a folder's archive layout, listed on first use
}

// The owner's own download from the Network Drives view: whose device asked, and
// the drive connection it was issued for.
type networkDownloadOwner struct {
	userID, deviceID, driveID, binding string
}

// Who a ticket's streams count against when sessions are divided.
func (d *networkDownload) downloader() string {
	if d.owner != nil {
		return "device\x00" + d.owner.deviceID
	}
	return d.values["viewer"]
}

// Whether the ticket's share, or its owner's device and drive, still allow it.
// Holds s.mu.
func (s *service) allowNetworkDownload(d *networkDownload) error {
	if d.owner == nil {
		_, err := s.openManagedShare(d.values["token"], d.values["viewer"], d.values["password_hash"])
		return err
	}
	u, n := s.state.Users[d.owner.userID], s.state.NetworkDrives[d.owner.driveID]
	if s.fatal || u == nil || u.State != "active" || !active(u.Devices[d.owner.deviceID]) {
		return errors.New("device access revoked or not enrolled")
	}
	if n == nil || n.UserID != u.ID || networkShareBinding(n) != d.owner.binding {
		return errors.New("Network drive was disconnected.")
	}
	return nil
}

// The drive a ticket reads from, or nil once it is disconnected. Holds s.mu.
func (s *service) networkDownloadDrive(d *networkDownload) *networkDrive {
	if d.owner != nil {
		if s.allowNetworkDownload(d) != nil {
			return nil
		}
		return s.state.NetworkDrives[d.owner.driveID]
	}
	r := s.state.Shares[d.values["token"]]
	if r == nil || !s.networkShareConnected(r) {
		return nil
	}
	return s.state.NetworkDrives[r.NetworkDrive]
}

// network.download: a ticket for one file or folder of the owner's own drive,
// streamed by the relay exactly as a share's is. s.mu is held.
func (s *service) ownerNetworkDownload(u *user, d *device, v map[string]string) (map[string]any, error) {
	if s.relayPort.Load() == 0 {
		return nil, errors.New("lifedrive.download.unavailable")
	}
	// The stat releases s.mu, and rechecks the device and the drive after it.
	result, err := s.networkOperation(u, d, request{Op: "network.stat", Values: map[string]string{"id": v["id"], "path": v["path"]}})
	if err != nil {
		return nil, err
	}
	info, ok := result.(map[string]any)
	if !ok {
		return nil, errors.New("Cannot open this file or folder on the share.")
	}
	if folder, _ := info["folder"].(bool); !folder && info["version"] != v["version"] {
		return nil, errors.New("The file changed. Refresh the folder and download again.")
	}
	n := s.state.NetworkDrives[v["id"]]
	return s.addNetworkDownload(&networkDownload{full: path.Join("/", v["path"]),
		owner: &networkDownloadOwner{userID: u.ID, deviceID: d.ID, driveID: n.ID, binding: networkShareBinding(n)}}, n.Name, info)
}

// s.mu is held. Metadata came from an authorized, rechecked network stat.
func (s *service) issueNetworkDownload(v map[string]string, info map[string]any) (map[string]any, error) {
	full, err := networkSharePath(s.state.Shares[v["token"]], v["path"])
	if err != nil {
		return nil, err
	}
	return s.addNetworkDownload(&networkDownload{full: full,
		values: map[string]string{"token": v["token"], "viewer": v["viewer"], "password_hash": v["password_hash"], "path": v["path"]}}, "Shared folder", info)
}

// Completes a ticket from the stat's metadata and stores it; rootName names the
// archive of a drive's root. Holds s.mu.
func (s *service) addNetworkDownload(d *networkDownload, rootName string, info map[string]any) (map[string]any, error) {
	port := s.relayPort.Load()
	if port == 0 {
		return nil, errors.New("lifedrive.share.unavailable")
	}
	if s.networkDownloadsFull(d.downloader()) {
		return nil, errors.New("lifedrive.share.busy")
	}
	if s.networkDownloads == nil {
		s.networkDownloads = map[string]*networkDownload{}
	}
	for key, d := range s.networkDownloads {
		if d.expires <= now() && d.streams == 0 {
			delete(s.networkDownloads, key)
		}
	}
	// A ticket outlives its download for the resume lease, so a full table is mostly
	// finished or abandoned downloads. Refusing here locked every share out for up to
	// 24 hours; give the slot to the ticket idle longest. Only a table of streaming
	// tickets is busy.
	if len(s.networkDownloads) >= maxNetworkDownloads {
		var idlest string
		for key, d := range s.networkDownloads {
			if d.streams == 0 && (idlest == "" || d.expires < s.networkDownloads[idlest].expires) {
				idlest = key
			}
		}
		if idlest == "" {
			return nil, errors.New("lifedrive.share.busy")
		}
		delete(s.networkDownloads, idlest)
	}
	folder, _ := info["folder"].(bool)
	size, _ := info["size"].(int64)
	version, _ := info["version"].(string)
	name := path.Base(d.full)
	if name == "/" || name == "." || name == "" {
		name = rootName
	}
	if folder {
		name += ".zip"
	}
	d.name, d.folder, d.size, d.version = name, folder, size, version
	d.modified, d.expires = time.Now(), now()+networkDownloadStartSeconds
	ticket := randomID()
	id := digest(ticket)
	s.networkDownloads[id] = d
	// The browser builds the address from the host it already reached this node
	// at, plus the download relay port that carries the stream.
	return map[string]any{"ticket": ticket, "name": name, "folder": folder, "size": size, "port": port, "id": id}, nil
}

// network.download_status: how far this device's own downloads have got. They are
// named by id, which cannot be used to download, so a page may remember it. One the
// node no longer holds (expired, cancelled, or the service restarted) is left out.
// Holds s.mu.
func (s *service) networkDownloadStatus(u *user, d *device, v map[string]string) (map[string]any, error) {
	var ids []string
	if json.Unmarshal([]byte(v["ids"]), &ids) != nil || len(ids) > 100 {
		return nil, errors.New("lifedrive.request.invalid")
	}
	rows := []map[string]any{}
	for _, id := range ids {
		x := s.ownNetworkDownload(u, d, id)
		if x == nil || (x.expires <= now() && x.streams == 0) {
			continue
		}
		state, idle := "waiting", int64(0)
		switch {
		case x.done.Load():
			state = "done"
		case x.streams > 0:
			state = "sending"
		case x.started.Load():
			state, idle = "stopped", now()-x.stopped
		}
		rows = append(rows, map[string]any{"id": id, "state": state, "idle": idle, "sent": x.sent.Load(), "total": x.total.Load()})
	}
	return map[string]any{"downloads": rows}, nil
}

// network.download_cancel: ends the ticket and cuts its streams. Holds s.mu.
func (s *service) cancelNetworkDownload(u *user, d *device, v map[string]string) (map[string]any, error) {
	if x := s.ownNetworkDownload(u, d, v["id"]); x != nil {
		delete(s.networkDownloads, v["id"])
		for stream := range s.downloadStreams {
			if stream.download == x {
				stream.cancel()
			}
		}
	}
	return map[string]any{"cancelled": true}, nil
}

// The download with this id, if this device asked for it. Holds s.mu.
func (s *service) ownNetworkDownload(u *user, d *device, id string) *networkDownload {
	x := s.networkDownloads[id]
	if x == nil || x.owner == nil || x.owner.userID != u.ID || x.owner.deviceID != d.ID {
		return nil
	}
	return x
}

// Counts what a stream has written to the browser.
type downloadCounter struct {
	io.Writer
	sent *atomic.Int64
}

func (c downloadCounter) Write(b []byte) (int, error) {
	n, err := c.Writer.Write(b)
	c.sent.Add(int64(n))
	return n, err
}

// A request is allowed while the ticket is live and the share still allows it.
func (s *service) checkNetworkDownload(ctx context.Context, d *networkDownload) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.allowNetworkDownload(d)
}

func (s *service) renewNetworkDownload(d *networkDownload) {
	s.mu.Lock()
	d.expires = now() + networkDownloadResumeSeconds
	s.mu.Unlock()
}

// The drive's files as the ZIP planner and writer see them.
type smbTree struct {
	share *smb2.Share
	ctx   context.Context
	check func() error
}

func (t smbTree) retry(work func() error) error {
	return retryNetworkDownloadBusy(t.ctx, t.check, work)
}

func (t smbTree) open(file string) (*smb2.File, error) {
	remote, err := networkPath(file)
	if err != nil {
		return nil, err
	}
	var opened *smb2.File
	err = t.retry(func() error {
		// Keep the typed SMB error so temporary locks can be retried. This is
		// the same no-follow open used by openNetworkFile.
		opened, err = t.share.OpenReadNoFollow(remote)
		return err
	})
	return opened, err
}

func (t smbTree) Stat(directory string) (os.FileInfo, error) {
	file, err := t.Open(directory)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	return file.Stat()
}

func (t smbTree) List(directory string) ([]os.FileInfo, error) {
	folder, err := t.open(directory)
	if err != nil {
		return nil, err
	}
	defer folder.Close()
	var all []os.FileInfo
	for {
		entries, readErr := folder.Readdir(128)
		all = append(all, entries...)
		if readErr == io.EOF || (readErr == nil && len(entries) == 0) {
			return all, nil
		}
		if readErr != nil {
			return nil, readErr
		}
	}
}

func (t smbTree) Open(file string) (zipFile, error) {
	opened, err := t.open(file)
	if err != nil {
		return nil, err
	}
	return downloadSMBFile{File: opened, tree: t}, nil
}

var errNetworkBusy = errors.New("network drives busy")

// openDownloadShare opens one SMB session for a request. The share, the drive and its limits are read
// under the service lock; the caller releases the session and its slot.
func (s *service) openDownloadShare(ctx context.Context, d *networkDownload) (smbTree, func(), error) {
	var tree smbTree
	var release func()
	err := retryNetworkDownloadBusy(ctx, func() error { return s.checkNetworkDownload(ctx, d) }, func() error {
		var err error
		tree, release, err = s.openDownloadShareOnce(ctx, d)
		return err
	})
	return tree, release, err
}

func (s *service) openDownloadShareOnce(ctx context.Context, d *networkDownload) (smbTree, func(), error) {
	s.mu.Lock()
	drive := s.networkDownloadDrive(d)
	if drive == nil {
		s.mu.Unlock()
		return smbTree{}, nil, errors.New("share unavailable")
	}
	n := *drive
	password := ""
	var err error
	if !n.Guest {
		password, err = s.networkPassword(&n, nil)
	}
	if err != nil {
		s.mu.Unlock()
		return smbTree{}, nil, err
	}
	// A stream holds its session for as long as the transfer runs, possibly
	// hours, so it is bounded by admitDownloadStream, never the short-operation
	// slots (networkShareBusy, networkBusy): those once let one visitor's four
	// streams refuse every other share's browsing as busy for the whole
	// download.
	s.mu.Unlock()
	release := func() {}
	session, closeSession, err := connectNetworkSMB(ctx, n, password)
	if err != nil {
		release()
		return smbTree{}, nil, err
	}
	share, err := session.Mount(n.Share)
	if err != nil {
		closeSession()
		release()
		return smbTree{}, nil, err
	}
	share = share.WithContext(ctx)
	return smbTree{share: share, ctx: ctx, check: func() error { return s.checkNetworkDownload(ctx, d) }},
		func() { _ = share.Umount(); closeSession(); release() }, nil
}

// The archive's layout, listed from the drive the first time it is needed and kept for the ticket's life.
func (s *service) downloadPlan(ctx context.Context, d *networkDownload, tree smbTree) (*zipPlan, error) {
	d.planMu.Lock()
	defer d.planMu.Unlock()
	if d.plan != nil {
		return d.plan, nil
	}
	var plan *zipPlan
	check := func() error { return s.checkNetworkDownload(ctx, d) }
	err := retryNetworkDownloadBusy(ctx, check, func() error {
		var err error
		// A failed directory enumeration may have advanced its cursor. Start
		// the whole plan again, before headers or file bytes have been sent.
		plan, err = buildZipPlan(tree, d.full, strings.TrimSuffix(d.name, ".zip"), check)
		return err
	})
	if err != nil {
		return nil, err
	}
	d.plan = plan
	return plan, nil
}

// parseDownloadRange reads one byte range from a Range header: a start, an end (exclusive), whether
// the request asked for a part, and whether that part can be served. Anything it cannot read as a
// single range is treated as a request for everything, which RFC 9110 permits.
func parseDownloadRange(header string, total int64) (start, stop int64, partial, satisfiable bool) {
	header = strings.TrimSpace(header)
	if header == "" || !strings.HasPrefix(header, "bytes=") || strings.Contains(header, ",") {
		return 0, total, false, true
	}
	first, last, found := strings.Cut(strings.TrimPrefix(header, "bytes="), "-")
	if !found {
		return 0, total, false, true
	}
	first, last = strings.TrimSpace(first), strings.TrimSpace(last)
	switch {
	case first == "":
		length, err := strconv.ParseInt(last, 10, 64)
		if err != nil || length < 0 {
			return 0, total, false, true
		}
		if length == 0 || total == 0 {
			return 0, 0, true, false
		}
		return max(0, total-length), total, true, true
	default:
		from, err := strconv.ParseInt(first, 10, 64)
		if err != nil || from < 0 {
			return 0, total, false, true
		}
		to := total - 1
		if last != "" {
			parsed, err := strconv.ParseInt(last, 10, 64)
			if err != nil || parsed < from {
				return 0, total, false, true
			}
			to = min(parsed, total-1)
		}
		if from >= total {
			return 0, 0, true, false
		}
		return from, to + 1, true, true
	}
}

// Served by the LAN-only download relay (download_relay.go).
// A file is read from the drive at the offset asked for, and a folder's ZIP is regenerated
// identically (see network_zip.go); serveDownload writes the response.
func (s *service) networkDownloadHTTP(w http.ResponseWriter, r *http.Request, ticket string) {
	if r.Method != "GET" && r.Method != "HEAD" {
		w.WriteHeader(405)
		return
	}
	if len(ticket) != 43 {
		http.Error(w, "Download unavailable", 403)
		return
	}
	s.mu.Lock()
	// Files and Backups downloads share this route.
	if x := s.driveDownloads[digest(ticket)]; x != nil {
		s.mu.Unlock()
		s.driveDownloadHTTP(w, r, x)
		return
	}
	s.mu.Unlock()
	ctx, cancel := context.WithCancel(r.Context())
	defer cancel()
	stream := &downloadStream{cancel: cancel}
	d, err := s.acquireNetworkDownload(ctx, ticket, stream)
	if err != nil {
		if r.Context().Err() != nil {
			return
		}
		if errors.Is(err, errNetworkBusy) {
			w.Header().Set("Retry-After", "2")
			http.Error(w, "Download busy", 503)
			return
		}
		http.Error(w, "Download unavailable", 403)
		return
	}
	defer func() {
		s.mu.Lock()
		d.streams--
		d.stopped = now()
		d.expires = now() + networkDownloadResumeSeconds
		delete(s.downloadStreams, stream)
		s.mu.Unlock()
	}()
	if err := s.checkNetworkDownload(ctx, d); err != nil {
		http.Error(w, "Download unavailable", 403)
		return
	}
	s.renewNetworkDownload(d)

	var (
		tree    smbTree
		release func()
		plan    *zipPlan
		total   int64
		etag    string
		modTime = d.modified
		kind    = "application/octet-stream"
	)
	if d.folder {
		kind = "application/zip"
		var err error
		if tree, release, err = s.openDownloadShare(ctx, d); err != nil {
			if errors.Is(err, errNetworkBusy) {
				w.Header().Set("Retry-After", "2")
				http.Error(w, "Download busy", 503)
				return
			}
			http.Error(w, "Download unavailable", 502)
			return
		}
		defer release()
		if plan, err = s.downloadPlan(ctx, d, tree); err != nil {
			status := 502
			if errors.Is(err, errZipTooLarge) {
				status = 413
			}
			http.Error(w, "Download unavailable", status)
			return
		}
		total, etag, modTime = plan.total, plan.etag, plan.modified
	} else {
		sum := sha256.Sum256([]byte(d.version))
		total, etag = d.size, `"`+hex.EncodeToString(sum[:16])+`"`
	}
	d.total.Store(total)
	d.started.Store(true)
	if total == 0 {
		d.done.Store(true) // an empty file has no bytes to write
	}

	serveDownload(w, r, downloadBody{name: d.name, kind: kind, total: total, etag: etag, modified: modTime,
		write: func(start, stop int64, hooks zipHooks) error {
			if release == nil {
				var err error
				if tree, release, err = s.openDownloadShare(ctx, d); err != nil {
					return err
				}
				defer release()
			}
			d.sent.Store(start)
			out := downloadCounter{Writer: w, sent: &d.sent}
			var err error
			if plan != nil {
				if start > 0 {
					// Checks only: this runs beside the response and must not touch it.
					go plan.warm(ctx, tree, start, zipHooks{check: hooks.check})
				}
				err = plan.writeRange(ctx, tree, out, start, stop, hooks)
			} else {
				err = streamNetworkFile(ctx, tree, d, start, stop, out, hooks)
			}
			if err == nil && stop == total {
				d.done.Store(true)
			}
			return err
		}}, zipHooks{check: func() error { return s.checkNetworkDownload(ctx, d) }, progress: func() { s.renewNetworkDownload(d) }})
}

// What one download response carries: its name, type, size and identity, and how to write a span of
// it once the headers are out.
type downloadBody struct {
	name, kind string
	total      int64
	etag       string
	modified   time.Time
	write      func(start, stop int64, hooks zipHooks) error
}

// serveDownload answers a download with its headers and the range asked for. It answers Range
// requests, so a download that broke off continues where it stopped. Attachment and no-sniff headers
// prevent shared HTML from executing as the node's web app. It is shared by network-drive shares and
// by Files and Backups downloads (drive_downloads.go), which differ only in what they stream.
func serveDownload(w http.ResponseWriter, r *http.Request, body downloadBody, hooks zipHooks) {
	start, stop, partial, satisfiable := parseDownloadRange(r.Header.Get("Range"), body.total)
	// A range is honoured only for the same bytes it was asked against.
	if ifRange := r.Header.Get("If-Range"); ifRange != "" && ifRange != body.etag {
		start, stop, partial, satisfiable = 0, body.total, false, true
	}
	header := w.Header()
	header.Set("Content-Type", body.kind)
	header.Set("Content-Disposition", mime.FormatMediaType("attachment", map[string]string{"filename": body.name}))
	header.Set("X-Content-Type-Options", "nosniff")
	header.Set("Cache-Control", "no-store")
	header.Set("Referrer-Policy", "no-referrer")
	header.Set("Accept-Ranges", "bytes")
	header.Set("ETag", body.etag)
	header.Set("Last-Modified", body.modified.UTC().Format(http.TimeFormat))
	if !satisfiable {
		header.Set("Content-Range", "bytes */"+strconv.FormatInt(body.total, 10))
		w.WriteHeader(http.StatusRequestedRangeNotSatisfiable)
		return
	}
	header.Set("Content-Length", strconv.FormatInt(stop-start, 10))
	if partial {
		header.Set("Content-Range", "bytes "+strconv.FormatInt(start, 10)+"-"+strconv.FormatInt(stop-1, 10)+"/"+strconv.FormatInt(body.total, 10))
		w.WriteHeader(http.StatusPartialContent)
	} else {
		w.WriteHeader(http.StatusOK)
	}
	if r.Method == "HEAD" || start == stop {
		return
	}
	// This listener's other endpoints may have a total write timeout. Streaming downloads renew an
	// idle deadline rather than imposing a total duration cap.
	control := http.NewResponseController(w)
	renew := hooks.progress
	hooks.progress = func() {
		_ = control.SetWriteDeadline(time.Now().Add(90 * time.Second))
		_ = control.Flush()
		if renew != nil {
			renew()
		}
	}
	// A failed or interrupted stream must not look like a finished download: the connection is cut,
	// so the browser keeps what it has and can continue it.
	if err := body.write(start, stop, hooks); err != nil {
		// Do not log paths, tickets, credentials, or raw upstream error text.
		if r.Context().Err() == nil {
			var response *smb2.ResponseError
			if errors.As(err, &response) {
				log.Printf("download stream interrupted: SMB status 0x%08x", response.Code)
			} else {
				log.Printf("download stream interrupted: error type %T", err)
			}
		}
		panic(http.ErrAbortHandler)
	}
}

// streamNetworkFile writes [start, stop) of a single file, refusing it if it has changed since the
// ticket was issued.
func streamNetworkFile(ctx context.Context, tree smbTree, d *networkDownload, start, stop int64, out io.Writer, hooks zipHooks) error {
	file, err := tree.Open(d.full)
	if err != nil {
		return err
	}
	defer file.Close()
	same := func() error {
		info, err := file.Stat()
		if err != nil {
			return err
		}
		if !info.Mode().IsRegular() || networkVersion(info) != d.version {
			return errors.New("file changed")
		}
		return nil
	}
	if err := same(); err != nil {
		return err
	}
	if err := readSpan(ctx, file, start, stop, hooks, func(chunk []byte, _ int64) error {
		_, err := out.Write(chunk)
		return err
	}); err != nil {
		return err
	}
	return same()
}
