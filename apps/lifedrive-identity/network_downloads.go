package main

import (
	"archive/zip"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"mime"
	"net/http"
	"os"
	"path"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/hirochachacha/go-smb2"
)

const networkDownloadChunk = 512 * 1024

// Tickets are transient capabilities, scoped to one selected path. Neither an
// SMB credential nor the share's password digest is put into a download URL.
type networkDownload struct {
	values        map[string]string
	name, version string
	folder        bool
	size          int64
	expires       int64 // guarded by service.mu; active reads renew the idle lease
	ctx           context.Context
	cancel        context.CancelFunc
	reader        *io.PipeReader
	writer        *io.PipeWriter
	timer         *time.Timer
	mu            sync.Mutex // exactly one bounded chunk in flight per download
	started       bool
	done          bool
	offset        int64
	lastOffset    int64
	last          []byte
	lastEOF       bool
}

// s.mu is held. Metadata came from an authorized, rechecked network stat.
func (s *service) issueNetworkDownload(v map[string]string, info map[string]any) (map[string]any, error) {
	if s.networkDownloads == nil {
		s.networkDownloads = map[string]*networkDownload{}
	}
	for key, d := range s.networkDownloads {
		if d.expires <= now() {
			delete(s.networkDownloads, key)
			d.cancel()
			d.reader.CloseWithError(context.Canceled)
		}
	}
	if len(s.networkDownloads) >= 16 {
		return nil, errors.New("lifedrive.share.busy")
	}
	folder, _ := info["folder"].(bool)
	size, _ := info["size"].(int64)
	version, _ := info["version"].(string)
	r := s.state.Shares[v["token"]]
	full, err := networkSharePath(r, v["path"])
	if err != nil {
		return nil, err
	}
	name := path.Base(full)
	if name == "/" || name == "." || name == "" {
		name = "Shared folder"
	}
	if folder {
		name += ".zip"
	}
	ctx, cancel := context.WithCancel(context.Background())
	reader, writer := io.Pipe()
	d := &networkDownload{values: map[string]string{"token": v["token"], "viewer": v["viewer"], "password_hash": v["password_hash"], "path": v["path"]}, name: name, folder: folder, size: size, version: version, expires: now() + 120, ctx: ctx, cancel: cancel, reader: reader, writer: writer, lastOffset: -1}
	d.timer = time.AfterFunc(2*time.Minute, func() { cancel(); reader.CloseWithError(context.DeadlineExceeded) })
	ticket := randomID()
	s.networkDownloads[digest(ticket)] = d
	result := map[string]any{"ticket": ticket, "name": name, "folder": folder, "size": size}
	if s.photoReady {
		result["url"] = strings.TrimRight(s.cfg.PhotoUploadURL, "/") + "/v1/network-download/" + ticket
	}
	return result, nil
}

func (s *service) checkNetworkDownload(d *networkDownload) error {
	if err := d.ctx.Err(); err != nil {
		return err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	_, err := s.openManagedShare(d.values["token"], d.values["viewer"], d.values["password_hash"])
	return err
}

// The same pull protocol serves native HTTP and the MApp's HTTP streaming
// bridge. Backpressure never buffers the whole file. Replaying the
// most recently delivered offset reuses its single cached chunk.
func (s *service) networkDownloadCall(ticket, op string, offset int64) (map[string]any, error) {
	if len(ticket) != 43 {
		return nil, errors.New("download unavailable")
	}
	s.mu.Lock()
	d := s.networkDownloads[digest(ticket)]
	if d == nil || d.expires <= now() {
		s.mu.Unlock()
		return nil, errors.New("download expired")
	}
	if op == "close" {
		delete(s.networkDownloads, digest(ticket))
		s.mu.Unlock()
		d.cancel()
		d.reader.CloseWithError(context.Canceled)
		d.timer.Stop()
		return map[string]any{"closed": true}, nil
	}
	if _, err := s.openManagedShare(d.values["token"], d.values["viewer"], d.values["password_hash"]); err != nil {
		s.mu.Unlock()
		d.cancel()
		d.reader.CloseWithError(err)
		return nil, err
	}
	d.expires = now() + 90
	s.mu.Unlock()

	d.mu.Lock()
	defer d.mu.Unlock()
	d.timer.Reset(90 * time.Second)
	if op == "head" {
		contentType := "application/octet-stream"
		if d.folder {
			contentType = "application/zip"
		}
		return map[string]any{"name": d.name, "folder": d.folder, "size": strconv.FormatInt(d.size, 10), "content_type": contentType, "disposition": mime.FormatMediaType("attachment", map[string]string{"filename": d.name})}, nil
	}
	if op != "read" || offset < 0 {
		return nil, errors.New("invalid download request")
	}
	if d.lastOffset == offset {
		return map[string]any{"bytes": base64.StdEncoding.EncodeToString(d.last), "eof": d.lastEOF}, nil
	}
	if d.done || offset != d.offset {
		return nil, errors.New("invalid download offset")
	}
	if !d.started {
		d.started = true
		go func() { err := s.produceNetworkDownload(d); d.writer.CloseWithError(err) }()
	}
	data := make([]byte, networkDownloadChunk)
	n, err := io.ReadFull(d.reader, data)
	if err != nil && err != io.EOF && err != io.ErrUnexpectedEOF {
		d.cancel()
		return nil, errors.New("network download interrupted")
	}
	if err := s.checkNetworkDownload(d); err != nil {
		d.cancel()
		d.reader.CloseWithError(err)
		return nil, err
	}
	eof := err == io.EOF || err == io.ErrUnexpectedEOF
	d.lastOffset = offset
	d.last = data[:n]
	d.offset += int64(n)
	d.lastEOF = eof
	d.done = eof
	return map[string]any{"bytes": base64.StdEncoding.EncodeToString(d.last), "eof": eof}, nil
}

// Progress is renewed on bytes consumed by the pipe reader, including small files; a large-file or many-small-file transfer may run
// indefinitely as long as it continues to make progress.
type networkDownloadSink struct {
	service  *service
	download *networkDownload
}

func (w networkDownloadSink) Write(data []byte) (int, error) {
	if err := w.service.checkNetworkDownload(w.download); err != nil {
		return 0, err
	}
	n, err := w.download.writer.Write(data)
	if n > 0 && w.download.ctx.Err() == nil {
		w.download.timer.Reset(90 * time.Second)
		w.service.mu.Lock()
		w.download.expires = now() + 90
		w.service.mu.Unlock()
	}
	return n, err
}

func (s *service) produceNetworkDownload(d *networkDownload) error {
	s.mu.Lock()
	r := s.state.Shares[d.values["token"]]
	if r == nil || !s.networkShareConnected(r) {
		s.mu.Unlock()
		return errors.New("share unavailable")
	}
	full, err := networkSharePath(r, d.values["path"])
	if err != nil {
		s.mu.Unlock()
		return err
	}
	n := *s.state.NetworkDrives[r.NetworkDrive]
	password := ""
	if !n.Guest {
		password, err = s.networkPassword(&n, nil)
	}
	if err != nil || s.networkShareBusy >= 4 || s.networkBusy >= 8 {
		s.mu.Unlock()
		return errors.New("network drives busy")
	}
	s.networkShareBusy++
	s.networkBusy++
	s.mu.Unlock()
	defer func() { s.mu.Lock(); s.networkShareBusy--; s.networkBusy--; s.mu.Unlock() }()
	if err := s.checkNetworkDownload(d); err != nil {
		return err
	}
	session, closeSession, err := connectNetworkSMB(d.ctx, n, password)
	if err != nil {
		return err
	}
	defer closeSession()
	share, err := session.Mount(n.Share)
	if err != nil {
		return err
	}
	defer share.Umount()
	share = share.WithContext(d.ctx)
	remote, err := networkPath(full)
	if err != nil {
		return err
	}
	output := networkDownloadSink{service: s, download: d}
	if !d.folder {
		return s.streamNetworkFile(d, share, remote, d.version, output)
	}
	archive := zip.NewWriter(output)
	if err := s.streamNetworkFolder(d, share, full, strings.TrimSuffix(d.name, ".zip"), archive); err != nil {
		return err
	}
	if err := s.checkNetworkDownload(d); err != nil {
		return err
	}
	return archive.Close()
}

func (s *service) streamNetworkFile(d *networkDownload, share *smb2.Share, remote, version string, out io.Writer) error {
	file, err := openNetworkFile(share, remote)
	if err != nil {
		return err
	}
	defer file.Close()
	before, err := file.Stat()
	if err != nil || !before.Mode().IsRegular() || networkVersion(before) != version {
		return errors.New("file changed")
	}
	buffer := make([]byte, networkDownloadChunk)
	for offset := int64(0); offset < before.Size(); {
		if err := s.checkNetworkDownload(d); err != nil {
			return err
		}
		count := int64(len(buffer))
		if before.Size()-offset < count {
			count = before.Size() - offset
		}
		n, readErr := readAtParallel(file, buffer[:count], offset)
		if readErr != nil && readErr != io.EOF {
			return readErr
		}
		if int64(n) != count {
			return io.ErrUnexpectedEOF
		}
		after, err := file.Stat()
		if err != nil || networkVersion(after) != version {
			return errors.New("file changed")
		}
		if err := s.checkNetworkDownload(d); err != nil {
			return err
		}
		if _, err := out.Write(buffer[:n]); err != nil {
			return err
		}
		offset += int64(n)
	}
	after, err := file.Stat()
	if err != nil || networkVersion(after) != version {
		return errors.New("file changed")
	}
	return s.checkNetworkDownload(d)
}

// Generate ZIP64 incrementally. The archive's central directory is emitted
// only when all source reads and authorization checks have succeeded.
func (s *service) streamNetworkFolder(d *networkDownload, share *smb2.Share, full, name string, archive *zip.Writer) error {
	if err := s.checkNetworkDownload(d); err != nil {
		return err
	}
	remote, err := networkPath(full)
	if err != nil {
		return err
	}
	directory, err := openNetworkFile(share, remote)
	if err != nil {
		return err
	}
	defer directory.Close()
	info, err := directory.Stat()
	if err != nil || !info.IsDir() {
		return errors.New("folder unavailable")
	}
	header := &zip.FileHeader{Name: name + "/", Method: zip.Store, Modified: info.ModTime()}
	header.SetMode(info.Mode())
	if _, err := archive.CreateHeader(header); err != nil {
		return err
	}
	for {
		entries, readErr := directory.Readdir(128)
		if readErr != nil && readErr != io.EOF {
			return readErr
		}
		for _, info := range entries {
			if strings.HasPrefix(info.Name(), ".") || !networkComponent(info.Name()) || info.Mode()&os.ModeSymlink != 0 {
				continue
			}
			child := path.Join(full, info.Name())
			relative := name + "/" + info.Name()
			if info.IsDir() {
				if err := s.streamNetworkFolder(d, share, child, relative, archive); err != nil {
					return err
				}
				continue
			}
			if !info.Mode().IsRegular() {
				continue
			}
			header := &zip.FileHeader{Name: relative, Method: zip.Store, Modified: info.ModTime(), UncompressedSize64: uint64(info.Size())}
			header.SetMode(info.Mode())
			out, err := archive.CreateHeader(header)
			if err != nil {
				return err
			}
			remote, err := networkPath(child)
			if err != nil {
				return err
			}
			if err := s.streamNetworkFile(d, share, remote, networkVersion(info), out); err != nil {
				return err
			}
		}
		if readErr == io.EOF || len(entries) == 0 {
			return nil
		}
	}
}

// Also available through an existing public HTTPS listener. Attachment and
// no-sniff headers prevent shared HTML from executing as the node's web app.
func (s *service) networkDownloadHTTP(w http.ResponseWriter, r *http.Request) {
	if r.Method != "GET" && r.Method != "HEAD" {
		w.WriteHeader(405)
		return
	}
	ticket := strings.TrimPrefix(r.URL.Path, "/v1/network-download/")
	head, err := s.networkDownloadCall(ticket, "head", 0)
	if err != nil {
		http.Error(w, "Download unavailable", 403)
		return
	}
	w.Header().Set("Content-Type", head["content_type"].(string))
	w.Header().Set("Content-Disposition", head["disposition"].(string))
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Referrer-Policy", "no-referrer")
	if head["folder"] == false {
		w.Header().Set("Content-Length", head["size"].(string))
	}
	if r.Method == "HEAD" {
		return
	}
	defer s.networkDownloadCall(ticket, "close", 0)
	stop := context.AfterFunc(r.Context(), func() { s.networkDownloadCall(ticket, "close", 0) })
	defer stop()
	// This listener's other endpoints may have a total write timeout. Streaming
	// downloads renew an idle deadline rather than imposing a total duration cap.
	control := http.NewResponseController(w)
	for offset := int64(0); ; {
		if r.Context().Err() != nil {
			return
		}
		part, err := s.networkDownloadCall(ticket, "read", offset)
		if err != nil {
			panic(http.ErrAbortHandler)
		}
		data, err := base64.StdEncoding.DecodeString(part["bytes"].(string))
		if err != nil {
			panic(http.ErrAbortHandler)
		}
		_ = control.SetWriteDeadline(time.Now().Add(90 * time.Second))
		if _, err = w.Write(data); err != nil {
			return
		}
		offset += int64(len(data))
		if part["eof"] == true {
			return
		}
	}
}

func (s *service) networkDownloadRPC(packet string) map[string]any {
	var v struct {
		Ticket string `json:"ticket"`
		Op     string `json:"op"`
		Offset int64  `json:"offset"`
	}
	if len(packet) > 1024 || json.Unmarshal([]byte(packet), &v) != nil {
		return map[string]any{"download_error": "invalid request"}
	}
	result, err := s.networkDownloadCall(v.Ticket, v.Op, v.Offset)
	if err != nil {
		return map[string]any{"download_error": "network download interrupted or expired"}
	}
	return result
}
