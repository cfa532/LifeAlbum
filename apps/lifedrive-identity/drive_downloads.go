package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"path"
	"time"
)

// Files and Backups download a folder, or several items selected in one folder, as one ZIP that this
// service streams (network_zip.go). The browser used to fetch every file and build the archive in its
// own memory, which for a folder of a thousand files took minutes before anything was saved and
// stopped at 4 GiB; a selection was downloaded file by file, and the browser asked about every one.
//
// The archive is planned from the user's catalog as it was when the ticket was issued. Every file in
// it is an immutable CID, so the bytes cannot change under a download that resumes the next day. The
// stream leaves the node the way a network-drive share's does: the tus-server relays
// /v1/network-download/<ticket> (tus_download.go), so it needs no new port or route there.

type driveDownload struct {
	userID, deviceID string
	name             string // the archive's file name
	expires          int64  // guarded by service.mu
	streams          int    // guarded by service.mu
	plan             *zipPlan
	tree             catalogZipTree
	// One file chosen on its own streams as itself, under its own name, not as a ZIP.
	file *catalogZipFile
}

// s.mu is held, and released while the catalog is read.
func (s *service) issueDriveDownload(u *user, d *device, area string, v map[string]string) (map[string]any, error) {
	port := s.tusPort.Load()
	if port == 0 {
		return nil, errors.New("lifedrive.download.unavailable")
	}
	var paths []string
	if json.Unmarshal([]byte(v["paths"]), &paths) != nil || len(paths) == 0 || len(paths) > maxItems {
		return nil, errors.New("lifedrive.request.invalid")
	}
	owner, err := storageUser(u, area)
	if err != nil {
		return nil, err
	}
	s.mu.Unlock()
	name, tree, plan, file, err := s.runtime.planDriveDownload(owner, paths)
	s.mu.Lock()
	if err != nil {
		return nil, err
	}
	if u.State != "active" || !active(d) {
		return nil, errors.New("device access revoked or not enrolled")
	}
	if s.driveDownloads == nil {
		s.driveDownloads = map[string]*driveDownload{}
	}
	for key, x := range s.driveDownloads {
		if x.expires <= now() && x.streams == 0 {
			delete(s.driveDownloads, key)
		}
	}
	// As for network shares: a full table is mostly finished or abandoned downloads, so the ticket
	// idle longest gives up its slot.
	if len(s.driveDownloads) >= maxNetworkDownloads {
		var idlest string
		for key, x := range s.driveDownloads {
			if x.streams == 0 && (idlest == "" || x.expires < s.driveDownloads[idlest].expires) {
				idlest = key
			}
		}
		if idlest == "" {
			return nil, errors.New("lifedrive.download.busy")
		}
		delete(s.driveDownloads, idlest)
	}
	ticket := randomID()
	s.driveDownloads[digest(ticket)] = &driveDownload{userID: u.ID, deviceID: d.ID, name: name,
		expires: now() + networkDownloadStartSeconds, plan: plan, tree: tree, file: file}
	size := file.size()
	if plan != nil {
		size = plan.total
	}
	return map[string]any{"ticket": ticket, "name": name, "size": size, "port": port}, nil
}

// A request is allowed while the device that asked for the ticket is still enrolled.
func (s *service) checkDriveDownload(ctx context.Context, x *driveDownload) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	u := s.state.Users[x.userID]
	if s.fatal || u == nil || u.State != "active" || !active(u.Devices[x.deviceID]) {
		return errors.New("device access revoked or not enrolled")
	}
	return nil
}

func (s *service) renewDriveDownload(x *driveDownload) {
	s.mu.Lock()
	x.expires = now() + networkDownloadResumeSeconds
	s.mu.Unlock()
}

// Reached through networkDownloadHTTP, which owns the route and has checked the method and ticket shape.
func (s *service) driveDownloadHTTP(w http.ResponseWriter, r *http.Request, x *driveDownload) {
	s.mu.Lock()
	if x.expires <= now() || x.streams >= maxNetworkDownloadStreams {
		busy := x.expires > now()
		s.mu.Unlock()
		if busy {
			w.Header().Set("Retry-After", "2")
			http.Error(w, "Download busy", 503)
			return
		}
		http.Error(w, "Download unavailable", 403)
		return
	}
	x.streams++
	s.mu.Unlock()
	defer func() {
		s.mu.Lock()
		x.streams--
		x.expires = now() + networkDownloadResumeSeconds
		s.mu.Unlock()
	}()
	ctx := r.Context()
	check := func() error { return s.checkDriveDownload(ctx, x) }
	if err := check(); err != nil {
		http.Error(w, "Download unavailable", 403)
		return
	}
	s.renewDriveDownload(x)
	if f := x.file; f != nil {
		// A file's CID names its bytes, so it is also the identity a resumed range is checked against.
		serveDownload(w, r, downloadBody{name: x.name, kind: mediaTypeOf(x.name, "file"), total: f.info.size, etag: `"` + f.cid + `"`,
			modified: f.info.modified, write: func(start, stop int64, hooks zipHooks) error {
				return readSpan(ctx, *f, start, stop, hooks, func(chunk []byte, _ int64) error {
					_, err := w.Write(chunk)
					return err
				})
			}}, zipHooks{check: check, progress: func() { s.renewDriveDownload(x) }})
		return
	}
	plan := x.plan
	serveDownload(w, r, downloadBody{name: x.name, kind: "application/zip", total: plan.total, etag: plan.etag, modified: plan.modified,
		write: func(start, stop int64, hooks zipHooks) error {
			if start > 0 {
				// Checks only: this runs beside the response and must not touch it.
				go plan.warm(ctx, x.tree, start, zipHooks{check: hooks.check})
			}
			return plan.writeRange(ctx, x.tree, w, start, stop, hooks)
		}}, zipHooks{check: check, progress: func() { s.renewDriveDownload(x) }})
}

// planDriveDownload fixes the archive for paths, which must all sit in one folder. One folder is
// archived under its own name; anything else is archived under the name of the folder it was chosen in.
// One file on its own is not archived: it is returned to be streamed as itself.
func (rt *runtime) planDriveDownload(u *user, paths []string) (string, catalogZipTree, *zipPlan, *catalogZipFile, error) {
	tree := catalogZipTree{rt: rt, nodes: map[string]*catalogZipNode{}}
	var root, rootName string
	var single *catalogZipFile
	err := rt.readCatalog(u, func(ix *catalogIndex) error {
		parent, seen := "", map[string]bool{}
		var chosen []catalogObject
		for _, value := range paths {
			clean, err := normalizeObjectPath(value)
			if err != nil {
				return errors.New("lifedrive.request.invalid")
			}
			if parent == "" {
				parent = parentPath(clean)
			} else if parentPath(clean) != parent {
				return errors.New("lifedrive.request.invalid")
			}
			if seen[clean] {
				continue
			}
			seen[clean] = true
			o, err := catalogResolve(ix, u.CatalogArea, clean)
			if err != nil {
				return err
			}
			chosen = append(chosen, o)
		}
		if len(chosen) == 1 && chosen[0].Kind != "folder" {
			single = &catalogZipFile{rt: rt, cid: chosen[0].CID, info: catalogInfo(chosen[0])}
			return nil
		}
		if len(chosen) == 1 && chosen[0].Kind == "folder" {
			root, rootName = path.Join(parent, chosen[0].Name), chosen[0].Name
			return tree.add(ix, root, chosen[0], 0)
		}
		root, rootName = parent, path.Base(parent)
		if parent == "/" {
			rootName = "LePan"
		}
		top := &catalogZipNode{info: catalogZipInfo{name: rootName, modified: time.Now(), dir: true}}
		tree.nodes[root] = top
		for _, o := range chosen {
			top.children = append(top.children, catalogInfo(o))
			if err := tree.add(ix, path.Join(root, o.Name), o, 1); err != nil {
				return err
			}
		}
		return nil
	})
	if err != nil {
		return "", tree, nil, nil, err
	}
	if single != nil {
		if single.cid == "" {
			return "", tree, nil, nil, errors.New("lifedrive.file.not_found")
		}
		return single.info.name, tree, nil, single, nil
	}
	plan, err := buildZipPlan(tree, root, rootName, nil)
	if err != nil {
		return "", tree, nil, nil, err
	}
	return rootName + ".zip", tree, plan, nil, nil
}

// The catalog rows under the chosen items, copied out of the index so the archive keeps the files it
// was planned from, and so reading them never holds the catalog lock.
type catalogZipTree struct {
	rt    *runtime
	nodes map[string]*catalogZipNode // by drive path
}

type catalogZipNode struct {
	info     catalogZipInfo
	cid      string
	children []os.FileInfo // a folder's
}

func (t catalogZipTree) add(ix *catalogIndex, at string, o catalogObject, depth int) error {
	if depth > zipMaxDepth || len(t.nodes) >= zipMaxEntries {
		return errZipTooLarge
	}
	n := &catalogZipNode{info: catalogInfo(o), cid: o.CID}
	t.nodes[at] = n
	if o.Kind != "folder" {
		return nil
	}
	for _, id := range ix.childIDs(o.ID) {
		child := *ix.objects[id]
		n.children = append(n.children, catalogInfo(child))
		if err := t.add(ix, path.Join(at, child.Name), child, depth+1); err != nil {
			return err
		}
	}
	return nil
}

func (t catalogZipTree) Stat(directory string) (os.FileInfo, error) {
	n := t.nodes[directory]
	if n == nil {
		return nil, errors.New("lifedrive.file.not_found")
	}
	return n.info, nil
}

func (t catalogZipTree) List(directory string) ([]os.FileInfo, error) {
	n := t.nodes[directory]
	if n == nil || !n.info.dir {
		return nil, errors.New("lifedrive.drive.list_failed")
	}
	return n.children, nil
}

func (t catalogZipTree) Open(file string) (zipFile, error) {
	n := t.nodes[file]
	if n == nil || n.info.dir {
		return nil, errors.New("lifedrive.file.not_found")
	}
	return catalogZipFile{rt: t.rt, cid: n.cid, info: n.info}, nil
}

// A file's bytes, read by CID from Leither's loopback gateway (catalog_content.go).
type catalogZipFile struct {
	rt   *runtime
	cid  string
	info catalogZipInfo
}

func (f catalogZipFile) ReadAt(b []byte, off int64) (int, error) {
	if off >= f.info.size {
		return 0, io.EOF
	}
	count := min(int64(len(b)), f.info.size-off)
	data, err := f.rt.readContent(f.cid, off, count)
	if err != nil {
		return 0, err
	}
	n := copy(b, data)
	if int64(n) < count {
		return n, io.ErrUnexpectedEOF
	}
	if n < len(b) {
		return n, io.EOF
	}
	return n, nil
}

func (f catalogZipFile) Stat() (os.FileInfo, error) { return f.info, nil }
func (f catalogZipFile) Close() error               { return nil }

// Each piece is an HTTP range request to Leither's IPFS gateway, which answers one stream at a few
// MB/s and small requests slower still: on gen8 (2026-11-08) one 4 MiB request at a time gave
// 4.5 MB/s, eight 2 MiB requests in flight 17.7 MB/s. The 512 KiB chunks of 128 KiB pieces sized for
// SMB held a LAN download of a 70 GB folder to about 1 MB/s.
func (f catalogZipFile) readGeometry() (chunk, piece int) { return 16 << 20, 2 << 20 }

// size is nil-safe so a ZIP ticket, which has no single file, can ask too.
func (f *catalogZipFile) size() int64 {
	if f == nil {
		return 0
	}
	return f.info.size
}

type catalogZipInfo struct {
	name     string
	size     int64
	modified time.Time
	dir      bool
}

func catalogInfo(o catalogObject) catalogZipInfo {
	info := catalogZipInfo{name: o.Name, modified: time.Unix(o.Modified, 0), dir: o.Kind == "folder"}
	if !info.dir {
		info.size = o.Size
	}
	return info
}

func (i catalogZipInfo) Name() string       { return i.name }
func (i catalogZipInfo) Size() int64        { return i.size }
func (i catalogZipInfo) ModTime() time.Time { return i.modified }
func (i catalogZipInfo) IsDir() bool        { return i.dir }
func (i catalogZipInfo) Sys() any           { return nil }
func (i catalogZipInfo) Mode() os.FileMode {
	if i.dir {
		return os.ModeDir | 0o755
	}
	return 0o644
}
