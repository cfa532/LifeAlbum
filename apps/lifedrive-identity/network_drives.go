package main

import (
	"context"
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/hirochachacha/go-smb2"
)

// These records stay in the node's protected state, never in a published MiMei.
// Passwords are authenticated ciphertext bound to this node, user and drive.
type networkDrive struct {
	Guest    bool   `json:"guest,omitempty"`
	AddedAt  int64  `json:"added_at,omitempty"`
	ID       string `json:"id"`
	UserID   string `json:"user_id"`
	Name     string `json:"name"`
	Host     string `json:"host"`
	Share    string `json:"share"`
	Username string `json:"username"`
	Domain   string `json:"domain"`
	Secret   string `json:"secret"`
}

func (n networkDrive) public() map[string]any {
	return map[string]any{"id": n.ID, "name": n.Name, "host": n.Host, "share": n.Share, "read_only": true, "added_at": n.AddedAt, "guest": n.Guest}
}
func (s *service) networkCipher() (cipher.AEAD, error) {
	if s.tunnelKey == nil {
		return nil, errors.New("network drive credentials unavailable")
	}
	key := sha256.Sum256(append([]byte("lifedrive-network-credentials/v1\x00"), s.tunnelKey.Bytes()...))
	block, err := aes.NewCipher(key[:])
	if err != nil {
		return nil, err
	}
	return cipher.NewGCM(block)
}
func (s *service) networkPassword(n *networkDrive, password *string) (string, error) {
	a, err := s.networkCipher()
	if err != nil {
		return "", err
	}
	aad := []byte(n.UserID + "\x00" + n.ID)
	if password != nil {
		nonce := make([]byte, a.NonceSize())
		if _, err = rand.Read(nonce); err != nil {
			return "", err
		}
		return base64.RawStdEncoding.EncodeToString(a.Seal(nonce, nonce, []byte(*password), aad)), nil
	}
	b, err := base64.RawStdEncoding.DecodeString(n.Secret)
	if err != nil || len(b) < a.NonceSize() {
		return "", errors.New("network drive credentials unavailable")
	}
	plain, err := a.Open(nil, b[:a.NonceSize()], b[a.NonceSize():], aad)
	return string(plain), err
}

// Missing auth_mode preserves registered-user behavior for existing clients.
func (n *networkDrive) authentication(v map[string]string) error {
	switch v["auth_mode"] {
	case "guest":
		n.Guest = true
		n.Username, n.Domain = "", ""
	case "", "account":
		if n.Username == "" || len(n.Username) > 256 || len(n.Domain) > 256 || len(v["password"]) > 1024 {
			return errors.New("Enter your username and sign-in details, or select Guest.")
		}
	default:
		return errors.New("Choose Registered user or Guest.")
	}
	return nil
}

// Every request from a phone or browser passes through Leither's interpreter one at a time, so the
// number of requests, not the bytes in each, is what a shared-drive read costs. One read may carry
// up to this many bytes, and the node announces the limit (max_read in network.list and
// network.browse) so an app reads in pieces this large and the limit can be tuned here without
// releasing the apps. An app that has not heard it keeps to 512 KiB.
const maxNetworkRead = 4 * 1024 * 1024

func networkComponent(v string) bool {
	return v != "" && v != "." && v != ".." && len(v) <= 255 && !strings.ContainsAny(v, "/\\:\x00\r\n")
}
func networkPath(v string) (string, error) {
	if v == "" || v == "/" {
		return ".", nil
	}
	if len(v) > 4096 || !strings.HasPrefix(v, "/") || path.Clean(v) != v {
		return "", errors.New("invalid network path")
	}
	for _, part := range strings.Split(v[1:], "/") {
		if !networkComponent(part) {
			return "", errors.New("invalid network path")
		}
	}
	return strings.ReplaceAll(v[1:], "/", "\\"), nil
}

// dispatch holds s.mu. Release it for SMB I/O and recheck access before returning
// any bytes, including when a device or link was removed during the operation.
func (s *service) networkOperation(u *user, d *device, r request) (any, error) {
	v := r.Values
	if r.Op == "network.discover" || r.Op == "network.shares" {
		if !mobile(d) || !d.Manager {
			return nil, errors.New("Use a native device with device management permission to manage network drives.")
		}
		if r.Op == "network.discover" {
			return s.discoverNetworkDrives(u, d)
		}
		return s.listNetworkShares(u, d, v)
	}
	if r.Op == "network.list" {
		rows := []map[string]any{}
		for _, n := range s.state.NetworkDrives {
			if n.UserID == u.ID {
				rows = append(rows, n.public())
			}
		}
		sort.Slice(rows, func(i, j int) bool {
			if rows[i]["added_at"] != rows[j]["added_at"] {
				return rows[i]["added_at"].(int64) > rows[j]["added_at"].(int64)
			}
			return fmt.Sprint(rows[i]["name"]) < fmt.Sprint(rows[j]["name"])
		})
		return map[string]any{"drives": rows, "can_manage": mobile(d) && d.Manager, "max_read": maxNetworkRead, "import_to_files": true, "import_folder": true, "live_shares": true, "downloads": s.relayPort.Load() != 0}, nil
	}
	if r.Op == "network.add" || r.Op == "network.remove" || r.Op == "network.rename" {
		if !mobile(d) || !d.Manager {
			return nil, errors.New("Use a native device with device management permission to manage network drives.")
		}
	}
	if r.Op == "network.rename" {
		n := s.state.NetworkDrives[v["id"]]
		if n == nil || n.UserID != u.ID {
			return nil, errors.New("Network drive not found.")
		}
		name := strings.TrimSpace(v["name"])
		if !label(name) {
			return nil, errors.New("Enter a shorter, valid alias.")
		}
		previous := n.Name
		n.Name = name
		if err := s.save(); err != nil {
			n.Name = previous
			return nil, err
		}
		return n.public(), nil
	}
	if r.Op == "network.remove" {
		n := s.state.NetworkDrives[v["id"]]
		if n == nil || n.UserID != u.ID {
			return nil, errors.New("Network drive not found.")
		}
		// Permanently disable these links before the connection ID can be reused.
		revoked := []*managedShare{}
		for _, r := range s.state.Shares {
			if r.NetworkDrive == n.ID && r.UserID == u.ID && !r.Revoked {
				r.Revoked = true
				revoked = append(revoked, r)
			}
		}
		delete(s.state.NetworkDrives, n.ID)
		if err := s.save(); err != nil {
			s.state.NetworkDrives[n.ID] = n
			for _, r := range revoked {
				r.Revoked = false
			}
			return nil, err
		}
		// The pooled SMB session carries credentials the state no longer names.
		s.smb.evict(smbPoolKey(*n))
		s.runtime.thumbnails().forget(networkThumbnailPrefix(u.ID, n.ID))
		return map[string]any{"removed": true}, s.save()
	}
	var n networkDrive
	adding := r.Op == "network.add"
	if adding {
		count := 0
		for _, saved := range s.state.NetworkDrives {
			if saved.UserID == u.ID {
				count++
			}
		}
		if count >= 32 {
			return nil, errors.New("At most 32 network drives can be linked.")
		}
		n = networkDrive{ID: v["id"], UserID: u.ID, Name: strings.TrimSpace(v["name"]), Host: strings.TrimSpace(v["host"]), Share: strings.TrimSpace(v["share"]), Username: strings.TrimSpace(v["username"]), Domain: strings.TrimSpace(v["domain"])}
		if err := n.authentication(v); err != nil {
			return nil, err
		}
		if !label(n.Name) || !networkComponent(n.ID) || !networkComponent(n.Share) || len(n.Host) > 253 || n.Host == "" || strings.ContainsAny(n.Host, "/\\@\x00\r\n ") {
			return nil, errors.New("Enter a name, server and share.")
		}
		if previous := s.state.NetworkDrives[n.ID]; previous != nil {
			if previous.UserID == u.ID && previous.Name == n.Name && previous.Host == n.Host && previous.Share == n.Share && previous.Username == n.Username && previous.Domain == n.Domain && previous.Guest == n.Guest {
				return previous.public(), nil
			}
			return nil, errors.New("Invalid network drive ID.")
		}
	} else {
		saved := s.state.NetworkDrives[v["id"]]
		if saved == nil || saved.UserID != u.ID {
			return nil, errors.New("Network drive not found.")
		}
		n = *saved
	}
	password := v["password"]
	if n.Guest {
		password = ""
	} else if !adding {
		var err error
		password, err = s.networkPassword(&n, nil)
		if err != nil {
			return nil, errors.New("Reconnect this network drive from a native app.")
		}
	}
	remote, err := networkPath(v["path"])
	if err != nil {
		return nil, err
	}
	if r.Op == "network.preview" {
		return s.networkPreview(n, password, "device\x00"+d.ID, v["path"], v["version"]), nil
	}
	if r.Op == "network.previews" {
		return s.networkPreviews(n, password, "device\x00"+d.ID, v)
	}
	if s.networkBusy >= 8 {
		return nil, errors.New("Network drives are busy. Try again shortly.")
	}
	s.networkBusy++
	s.mu.Unlock()
	result, err := s.networkSMB(n, password, r.Op, remote, v)
	s.mu.Lock()
	s.networkBusy--
	if s.fatal || u.State != "active" || !active(d) {
		return nil, errors.New("device access revoked or not enrolled")
	}
	if err != nil {
		return nil, err
	}
	if adding {
		if !d.Manager {
			return nil, errors.New("device manager permission required")
		}
		// Count again because another connection may have completed while unlocked.
		count := 0
		for _, saved := range s.state.NetworkDrives {
			if saved.UserID == u.ID {
				count++
			}
		}
		if count >= 32 {
			return nil, errors.New("At most 32 network drives can be linked.")
		}
		if previous := s.state.NetworkDrives[n.ID]; previous != nil {
			if previous.UserID == u.ID && previous.Name == n.Name && previous.Host == n.Host && previous.Share == n.Share && previous.Username == n.Username && previous.Domain == n.Domain && previous.Guest == n.Guest {
				return previous.public(), nil
			}
			return nil, errors.New("Invalid network drive ID.")
		}
		if !n.Guest {
			n.Secret, err = s.networkPassword(&n, &password)
			if err != nil {
				return nil, err
			}
		}
		if s.state.NetworkDrives == nil {
			s.state.NetworkDrives = map[string]*networkDrive{}
		}
		n.AddedAt = time.Now().UnixMilli()
		s.state.NetworkDrives[n.ID] = &n
		if err = s.save(); err != nil {
			return nil, err
		}
		return n.public(), nil
	}
	current := s.state.NetworkDrives[n.ID]
	if current == nil || current.UserID != u.ID || current.ID != n.ID || current.Host != n.Host || current.Share != n.Share || current.Username != n.Username || current.Domain != n.Domain || current.Secret != n.Secret || current.Guest != n.Guest || current.AddedAt != n.AddedAt {
		// A thumbnail finished after the removal must not outlive the connection.
		s.runtime.thumbnails().forget(networkThumbnailPrefix(u.ID, n.ID))
		return nil, errors.New("Network drive was disconnected.")
	}
	if r.Op == "network.browse" {
		if answer, ok := result.(map[string]any); ok {
			if entries, ok := answer["entries"].([]map[string]any); ok {
				// Covers for the whole page start now, in listing order; see
				// warmNetworkPreviews. Off the lock: it only queues.
				go s.warmNetworkPreviews(n, password, "device\x00"+d.ID, entries)
			}
		}
	}
	return result, nil
}

// One foreground SMB operation on a pooled session; see network_smb_pool.go.
// A reused session the server has since closed (NAS restart, idle disconnect)
// is dropped and tried once on a fresh connection. A session this call just
// established reports its error as-is: retrying cannot change it.
func (s *service) networkSMB(n networkDrive, password, op, remote string, v map[string]string) (any, error) {
	reading := op == "network.read"
	markForegroundSMB(reading)
	for attempt := 0; ; attempt++ {
		ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
		entry, fresh, err := s.smb.acquire(ctx, n, password)
		if err != nil {
			cancel()
			return nil, err
		}
		result, opErr := networkSMBOperation(entry.share.WithContext(ctx), op, remote, v)
		cancel()
		s.smb.release(entry)
		markForegroundSMB(reading)
		if opErr == nil || fresh || attempt > 0 {
			return result, opErr
		}
		s.smb.evictEntry(entry)
	}
}

func networkSMBOperation(share *smb2.Share, op, remote string, v map[string]string) (any, error) {
	if op == "network.add" {
		remote = "."
	}
	file, err := openNetworkFile(share, remote)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	if op == "network.stat" {
		info, err := file.Stat()
		if err != nil || (!info.Mode().IsRegular() && !info.IsDir()) {
			return nil, errors.New("Cannot open this file or folder on the share.")
		}
		return map[string]any{"folder": info.IsDir(), "size": info.Size(), "version": networkVersion(info), "max_read": maxNetworkRead}, nil
	}
	if op == "network.add" || op == "network.browse" {
		entries, e := file.Readdir(10001)
		if e != nil && e != io.EOF {
			return nil, errors.New("Cannot list this folder.")
		}
		if len(entries) > 10000 {
			return nil, errors.New("This folder exceeds the 10,000 item browsing limit.")
		}
		rows := []map[string]any{}
		for _, info := range entries {
			if strings.HasPrefix(info.Name(), ".") || !networkComponent(info.Name()) || info.Mode()&os.ModeSymlink != 0 {
				continue
			}
			rows = append(rows, map[string]any{"name": info.Name(), "path": path.Join("/", v["path"], info.Name()), "folder": info.IsDir(), "size": info.Size(), "version": networkVersion(info)})
		}
		sort.Slice(rows, func(i, j int) bool {
			a, b := rows[i], rows[j]
			if a["folder"] != b["folder"] {
				return a["folder"] == true
			}
			return fmt.Sprint(a["name"]) < fmt.Sprint(b["name"])
		})
		return map[string]any{"entries": rows, "max_read": maxNetworkRead}, nil
	}
	offset, e1 := strconv.ParseInt(v["offset"], 10, 64)
	count, e2 := strconv.Atoi(v["count"])
	if e1 != nil || e2 != nil || offset < 0 || count < 1 || count > maxNetworkRead {
		return nil, errors.New("Invalid file range.")
	}
	before, err := file.Stat()
	if err != nil || !before.Mode().IsRegular() || v["version"] != networkVersion(before) {
		return nil, errors.New("The file changed. Refresh the folder and download again.")
	}
	data := make([]byte, count)
	read, err := readAtParallel(file, data, offset)
	if err != nil && err != io.EOF {
		return nil, errors.New("Cannot read this file from the share.")
	}
	after, err := file.Stat()
	if err != nil || networkVersion(after) != networkVersion(before) {
		return nil, errors.New("The file changed. Refresh the folder and download again.")
	}
	return map[string]any{"data": base64.StdEncoding.EncodeToString(data[:read]), "size": before.Size()}, nil
}

// readAtParallel fills b from off with several SMB reads in flight at once. The library
// sends one read at a time per call, and many shares answer at most 64 KiB to each, so a
// large range is split and the pieces share the connection's credits. A short result means
// the end of the file, as with ReadAt.
func readAtParallel(file io.ReaderAt, b []byte, off int64) (int, error) {
	return readAtPieces(file, b, off, 128*1024, 8)
}

// readAtPieces is readAtParallel with the piece size and the number in flight given.
func readAtPieces(file io.ReaderAt, b []byte, off int64, piece, inFlight int) (int, error) {
	if len(b) <= piece {
		return file.ReadAt(b, off)
	}
	pieces := (len(b) + piece - 1) / piece
	counts := make([]int, pieces)
	failures := make([]error, pieces)
	slots := make(chan struct{}, inFlight)
	var wg sync.WaitGroup
	for i := 0; i < pieces; i++ {
		lo, hi := i*piece, min(len(b), (i+1)*piece)
		slots <- struct{}{}
		wg.Add(1)
		go func() {
			defer wg.Done()
			defer func() { <-slots }()
			counts[i], failures[i] = file.ReadAt(b[lo:hi], off+int64(lo))
		}()
	}
	wg.Wait()
	total := 0
	for i := range counts {
		total += counts[i]
		if failures[i] != nil && !errors.Is(failures[i], io.EOF) {
			return total, failures[i]
		}
	}
	return total, nil
}

// openNetworkFile opens a path on the share without following a symlink outside the chosen subtree.
func openNetworkFile(share *smb2.Share, remote string) (*smb2.File, error) {
	file, err := share.OpenReadNoFollow(remote)
	if err != nil {
		return nil, errors.New("This path is unavailable or is a symbolic link.")
	}
	return file, nil
}

func networkVersion(info os.FileInfo) string {
	return fmt.Sprintf("%d:%d", info.Size(), info.ModTime().UnixNano())
}

// dialNetworkSMB resolves, dials and signs in without binding the session to
// the caller's deadline, so the connection can outlive one operation. The
// caller owns the returned session and connection on success.
func dialNetworkSMB(ctx context.Context, n networkDrive, password string) (*smb2.Session, net.Conn, error) {
	addresses, err := net.DefaultResolver.LookupIPAddr(ctx, n.Host)
	if err != nil {
		return nil, nil, errors.New("The node cannot resolve this server. Check its name or use a LAN IP address.")
	}
	var conn net.Conn
	for _, address := range addresses {
		// Resolve and dial the same address: DNS cannot redirect credentials to an
		// internet service. SMB is fixed to its standard port, never an arbitrary proxy.
		if !address.IP.IsPrivate() || address.IP.IsLoopback() {
			continue
		}
		dialer := net.Dialer{Timeout: 5 * time.Second}
		conn, err = dialer.DialContext(ctx, "tcp", net.JoinHostPort(address.IP.String(), "445"))
		if err == nil {
			break
		}
	}
	if conn == nil {
		return nil, nil, errors.New("The node cannot reach this LAN server on SMB port 445.")
	}
	initiator := &smb2.NTLMInitiator{User: n.Username, Password: password, Domain: n.Domain}
	if n.Guest {
		// SMB guest sessions cannot be signed. Only an explicit guest selection
		// relaxes our requirement; registered users never fall back to guest.
		initiator = &smb2.NTLMInitiator{User: "guest"}
	}
	dialer := smb2.Dialer{Negotiator: smb2.Negotiator{RequireMessageSigning: !n.Guest}, Initiator: initiator}
	session, err := dialer.DialContext(ctx, conn)
	if err != nil {
		conn.Close()
		if n.Guest {
			return nil, nil, errors.New("Guest access was refused. Use a registered user or check the server’s guest-sharing settings.")
		}
		return nil, nil, errors.New("SMB sign-in failed. Check the username, password and domain.")
	}
	return session, conn, nil
}

// One bounded SMB session; every caller owns its cleanup.
func connectNetworkSMB(ctx context.Context, n networkDrive, password string) (*smb2.Session, func(), error) {
	session, conn, err := dialNetworkSMB(ctx, n, password)
	if err != nil {
		return nil, nil, err
	}
	deadline, _ := ctx.Deadline()
	_ = conn.SetDeadline(deadline)
	session = session.WithContext(ctx)
	return session, func() { _ = session.Logoff(); _ = conn.Close() }, nil
}
