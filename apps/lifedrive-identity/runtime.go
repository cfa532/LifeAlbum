package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"sync"
	"time"
)

type loginReply struct {
	Sid string
	Uid string
}
type leitherRPC struct {
	MMDelRef func(string, string, ...string) (int, error)
	MMGetRef func(string, string, string) (map[string]int, error)
	Begin    func(string, int) error
	Commit   func(string) error
	Rollback func(string) error
	Get      func(string, string) (any, error)
	Hget     func(string, string, string) (any, error)
	Hset     func(string, string, string, any) (int64, error)
	Hdel     func(string, string, ...string) (int64, error)
	Hscan    func(string, string, string, string, int, bool) ([]catalogPair, error)

	LoginWithPPT func(string) (*loginReply, error)
	Logout       func(string, string) error
	GetVar       func(string, string, ...string) (any, error)
	MMCreate     func(string, string, string, string, byte, uint64) (string, error)
	MMOpen       func(string, string, string) (string, error)
	MMClose      func(string) error
	MMGetRight   func(string, string, string) (uint64, error)
	MFSetData    func(string, []byte, int64) (int, error)
	// Node-staged uploads are added to IPFS from this node's disk. See
	// importStagedFile.
	IpfsAdd    func(string, string) (string, error)
	MFTruncate func(string, int64) error
	MFGetData  func(string, int64, int) ([]byte, error)
	MFReaddir  func(string, int) (any, error)
	MMBackup   func(string, string, string, ...string) (string, error)
	RunMApp    func(string, map[string]string, []any) (any, error)
	// Reads served natively, so they never re-enter the interpreter. See
	// native_reads.go.
	MMOpenUrl     func(string, string) (string, error)
	MFGetSize     func(string) (int64, error)
	MFStat        func(string) (any, error)
	MFGetMimeType func(string) (string, error)
	FilesLs       func(string, string) ([]lsLink, error)
	FilesStat     func(string, string) (any, error)
	// Mutations, likewise served here rather than asked of the interpreter.
	// See native_writes.go.
	FilesMkdir func(string, string, bool) error
	FilesMv    func(string, string, string, bool) error
	FilesCopy  func(string, string, string, bool) error
	FilesRm    func(string, string, bool, bool) error
	FilesFlush func(string, string) (string, error)
	MFSetCid   func(string, string, string) (string, error)
	MMDelVers  func(string, string, ...string) (any, error)
	MMAddRef   func(string, string, ...string) (int, error)
	Set        func(string, string, any) error
	IpfsPinAdd func(string, bool, string) error
}

// Leither's lapi.LsLink, redeclared because this service does not import the
// interpreter's app packages. Field order and names must match what Hprose
// sends.
type lsLink struct {
	Name   string
	Hash   string
	Size   uint64
	Type   int
	Target string
}
type runtime struct {
	cfg          config
	rpc          leitherRPC
	upstreamOnce sync.Once
	upstream     *localUpstream
	// probe answers quickly or not at all; see probeFiles.
	probe struct {
		FilesLs func(string, string) ([]lsLink, error)
	}
	// messages drains a session's message queue; see drainMessages.
	messages struct {
		PullMsg func(string, int) (map[string]any, error)
	}
	// backupCatalog is MMBackup with catalogBackupTimeout; see publishCatalog.
	backupCatalog func(string, string, string, ...string) (string, error)
	// Guards the session and login-lock maps, never a Leither call.
	sessionsMu      sync.Mutex
	sessions        map[string]session
	loginLocks      map[string]*sync.Mutex
	storageMu       sync.Mutex
	uploadBackupsMu sync.Mutex
	uploadBackups   map[string]*uploadBackupJob
	postersOnce     sync.Once
	posters         *posterCache
	catalogsMu      sync.Mutex
	catalogs        map[string]*userCatalog
	// One running import per staged file; see importStagedFile.
	importsMu sync.Mutex
	imports   map[string]*stagedImport
	// Called when an import ends, so the commit worker collects its result.
	importDone func()
}

// prepare runs before the service accepts requests, so its compatibility
// probe does not nest inside a household_request. Request handlers must never
// use RunMApp.
func (rt *runtime) prepare() error {
	check := func() bool {
		value, err := rt.rpc.RunMApp("health", map[string]string{"aid": rt.cfg.AppID, "ver": rt.appVersion(), "entry": "health"}, []any{})
		if err != nil {
			return false
		}
		env, ok := normalize(value).(map[string]any)
		if !ok {
			return false
		}
		data, ok := env["data"].(map[string]any)
		return ok && (rt.cfg.Transport != "leither" || (number(data["household_transport"]) == 1 && number(data["household_rpc"]) == 1)) && env["success"] == true && number(data["household_protocol"]) == 1 && str(data, "node_id") == rt.cfg.NodeID
	}
	if check() {
		return rt.provideApplication()
	}
	if err := rt.command("mimei", "sync", "--mid", rt.cfg.AppID); err != nil {
		return errors.New("matching household application is not available on this node")
	}
	if !check() {
		return errors.New("install the matching LifeDrive household application before starting the identity service")
	}
	return rt.provideApplication()
}

func (rt *runtime) provideApplication() error {
	if err := rt.command("mimei", "provide", "--mid", rt.cfg.AppID); err != nil {
		return errors.New("could not provide the LifeDrive application on this node")
	}
	return nil
}

func newRuntime(cfg config) *runtime {
	rt := &runtime{cfg: cfg, sessions: map[string]session{}}
	client := rt.localRPCClient(45 * time.Second)
	client.UseService(&rt.rpc)
	// Finalizing a large staged video can outlast ordinary metadata/chunk RPCs,
	// and MFSetCid pins the whole drive tree recursively (51 seconds for a
	// 12,210-block backup drive, growing with the drive; still true on V0.24.27,
	// which measured 3m44s for a 19,756-block tree on 2026-09-19 -- only an
	// identical, already-pinned CID is skipped). Give only these calls a longer
	// deadline, within the HTTP server's five-minute response window; do not
	// slow failure detection for other operations.
	commitClient := rt.localRPCClient(3 * time.Minute)
	var commitRPC struct {
		MMBackup func(string, string, string, ...string) (string, error)
		MFSetCid func(string, string, string) (string, error)
	}
	commitClient.UseService(&commitRPC)
	// IpfsAdd imports a whole received file and Leither finishes it even when
	// the caller gives up, so it has no deadline. importStagedFile bounds how
	// long a request waits and never starts a second import of one file.
	importClient := rt.localRPCClient(0)
	var importRPC struct {
		IpfsAdd func(string, string) (string, error)
	}
	importClient.UseService(&importRPC)
	probeClient := rt.localRPCClient(probeTimeout)
	probeClient.UseService(&rt.probe)
	messageClient := rt.localRPCClient(time.Duration(messagePullSeconds+10) * time.Second)
	messageClient.UseService(&rt.messages)
	rt.rpc.MMBackup = commitRPC.MMBackup
	rt.rpc.MFSetCid = commitRPC.MFSetCid
	rt.rpc.IpfsAdd = importRPC.IpfsAdd
	catalogClient := rt.localRPCClient(catalogBackupTimeout)
	var catalogRPC struct {
		MMBackup func(string, string, string, ...string) (string, error)
	}
	catalogClient.UseService(&catalogRPC)
	rt.backupCatalog = catalogRPC.MMBackup
	return rt
}

// messagePullSeconds is how long one PullMsg waits for a message.
const messagePullSeconds = 5

// drainMessages reads and discards the session's messages until stop closes.
// A session's queue holds ten; once it is full every send to it waits three
// seconds. IpfsAdd progress and Leither's own notifications both land there,
// and nothing here uses them. login starts one drain per cached session.
func (rt *runtime) drainMessages(sid string, stop <-chan struct{}) {
	for {
		select {
		case <-stop:
			return
		default:
		}
		if _, err := rt.messages.PullMsg(sid, messagePullSeconds); err != nil {
			select {
			case <-stop:
				return
			case <-time.After(time.Second):
			}
		}
	}
}

// probeTimeout bounds the node-Files responsiveness check. A healthy listing
// of the work root answers in well under a second.
const probeTimeout = 15 * time.Second

// probeFiles lists the node-Files work root with a short deadline. On
// 2026-09-16 every node-Files call hung for minutes while mm:// reads still
// answered; committing then only piles waiting calls into Leither.
func (rt *runtime) probeFiles(sid string) error {
	if _, err := rt.probe.FilesLs(sid, "/lifedrive-work"); err != nil {
		return fmt.Errorf("leither files unresponsive: %v", err)
	}
	return nil
}

func (rt *runtime) command(args ...string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, rt.cfg.LeitherBinary, args...)
	cmd.Dir = rt.cfg.LeitherRoot
	// Leither's CLI may print private key material even on successful creation.
	// Neither output stream is ever returned to a client or recorded in a log.
	if err := cmd.Run(); err != nil {
		return errors.New("Leither identity operation failed")
	}
	return nil
}

// lpki signppt counts in minutes, not hours -- its own help says so, and its
// example uses 720 for twelve hours. One minute is ample: the passport is
// presented once, immediately, to LoginWithPPT, and never stored.
const passportMinutes = 1

// How long to keep reusing the session that login returns.
//
// This is deliberately not derived from the passport window. The session
// outlives it by a long way: minipc's log shows one sid serving requests over
// 44 minutes, across gaps of 7 and 36, and changing only when the service
// restarted. Leither does not publish the session lifetime, so this is a
// conservative reuse window rather than a known expiry -- a session that dies
// sooner is still caught by the authorization failure that purges it.
const sessionLifetime = 55 * time.Minute

type session struct {
	sid     string
	expires time.Time
	// stop ends the loop that empties this session's message queue.
	stop chan struct{}
}

// forget drops a user's cached session, so the next call logs in afresh.
func (rt *runtime) forget(u *user) {
	rt.sessionsMu.Lock()
	rt.dropSessionLocked(u.ID)
	rt.sessionsMu.Unlock()
}

// dropSessionLocked removes a user's cached session and stops its message drain.
// The caller holds sessionsMu.
func (rt *runtime) dropSessionLocked(id string) {
	if held, ok := rt.sessions[id]; ok {
		if held.stop != nil {
			close(held.stop)
		}
		delete(rt.sessions, id)
	}
}

// An in-flight request may fail after another request has renewed the session.
// Remove only the rejected session, never its replacement.
func (rt *runtime) forgetSession(u *user, sid string) {
	rt.sessionsMu.Lock()
	if rt.sessions[u.ID].sid == sid {
		rt.dropSessionLocked(u.ID)
	}
	rt.sessionsMu.Unlock()
}

func (rt *runtime) login(u *user) (string, error) {
	// Files, backups and previews can arrive together after a session expires.
	// Serialize the whole login for this user, including the cache check:
	// gencert/signppt share authority.ca and login.ppt, and racing writers can
	// truncate or remove another request's passport before LoginWithPPT reads it.
	// Other users and requests using the session map must remain independent.
	rt.sessionsMu.Lock()
	if rt.loginLocks == nil {
		rt.loginLocks = map[string]*sync.Mutex{}
	}
	gate := rt.loginLocks[u.ID]
	if gate == nil {
		gate = &sync.Mutex{}
		rt.loginLocks[u.ID] = gate
	}
	rt.sessionsMu.Unlock()
	gate.Lock()
	defer gate.Unlock()

	// Reuse the session until it actually expires. Signing a passport and
	// logging in again costs two lpki subprocesses and a round trip, and the
	// old code could only discover an expired session by spending a request to
	// have it refused. Renew a little early so a call cannot cross the boundary
	// between this check and Leither reading it.
	rt.sessionsMu.Lock()
	held := rt.sessions[u.ID]
	rt.sessionsMu.Unlock()
	if held.sid != "" && time.Now().Before(held.expires) {
		return held.sid, nil
	}
	dir := filepath.Join(rt.cfg.StateDir, "authorities", u.ID)
	if err := os.MkdirAll(dir, 0700); err != nil {
		return "", err
	}
	key := filepath.Join(dir, "authority.key")
	cert := filepath.Join(dir, "authority.ca")
	ppt := filepath.Join(dir, "login.ppt")
	if _, err := os.Stat(key); errors.Is(err, os.ErrNotExist) {
		if err = rt.command("lpki", "genkey", "-o", key); err != nil {
			return "", err
		}
	} else if err != nil {
		return "", err
	}
	if err := os.Chmod(key, 0600); err != nil {
		return "", err
	}
	if err := rt.command("lpki", "gencert", "-k", key, "-m", "name=lifedrive-user", "-o", cert); err != nil {
		return "", err
	}
	if err := os.Chmod(cert, 0600); err != nil {
		return "", err
	}
	if err := rt.command("lpki", "signppt", "-c", cert, "-p", strconv.Itoa(passportMinutes), "-m", "CertFor=Self", "-o", ppt); err != nil {
		return "", err
	}
	defer os.Remove(ppt)
	if err := os.Chmod(ppt, 0600); err != nil {
		return "", err
	}
	bytes, err := os.ReadFile(ppt)
	if err != nil {
		return "", err
	}
	result, err := rt.rpc.LoginWithPPT(string(bytes))
	if err != nil || result == nil || result.Sid == "" || result.Uid == "" {
		return "", errors.New("Leither user login failed")
	}
	if u.AuthorityUID != "" && u.AuthorityUID != result.Uid {
		return "", errors.New("user authority changed; refusing replacement")
	}
	u.AuthorityUID = result.Uid
	// Leither pushes notifications to a session whose queue holds ten. Once full,
	// every push waits three seconds (logged as sendmsg-timeout), which stalls the
	// node's calls: on gen8 a device approval took long enough that the waiting
	// phone gave up. Nothing here uses those messages, so empty the queue for as
	// long as the session is held.
	var stop chan struct{}
	if rt.messages.PullMsg != nil {
		stop = make(chan struct{})
		go rt.drainMessages(result.Sid, stop)
	}
	rt.sessionsMu.Lock()
	rt.dropSessionLocked(u.ID)
	rt.sessions[u.ID] = session{sid: result.Sid, expires: time.Now().Add(sessionLifetime), stop: stop}
	rt.sessionsMu.Unlock()
	return result.Sid, nil
}
func (rt *runtime) provision(u *user) error {
	sid, err := rt.login(u)
	if err != nil {
		return err
	}
	node, err := rt.rpc.GetVar("", "hostid")
	if err != nil || fmt.Sprint(node) != rt.cfg.NodeID {
		return errors.New("Leither node identity mismatch")
	}
	for _, item := range []struct {
		mid       *string
		ext, mark string
	}{{&u.DriveMID, "lifedrive.user-drive/v1", "drive:" + u.ID}, {&u.IdentityMID, "lifedrive.user-identity/v1", "identity:" + u.ID}} {
		mid, e := rt.rpc.MMCreate(sid, rt.cfg.AppID, item.ext, item.mark, 1, rt.cfg.PrivateRight)
		if e != nil || mid == "" {
			return errors.New("private MiMei creation failed")
		}
		if *item.mid != "" && *item.mid != mid {
			return errors.New("MiMei identity changed during provisioning")
		}
		*item.mid = mid
		right, rightErr := rt.rpc.MMGetRight(sid, mid, "")
		if rightErr != nil || right != rt.cfg.PrivateRight {
			return errors.New("private MiMei rights could not be verified")
		}
		// MMOpen allocates a handle even without read permission. Verify the
		// data operations, where Leither enforces the MiMei's rights.
		if err := rt.verifyPrivateRPC(mid, "cur"); err != nil {
			return err
		}
	}
	if err = rt.route(u, true); err != nil {
		return err
	}
	err = rt.initializeContainer(sid, u)
	if err != nil {
		return err
	}
	if err = rt.verifyPrivateRPC(u.DriveMID, "last"); err != nil {
		return err
	}
	handle, err := rt.rpc.MMOpen(sid, u.DriveMID, "last")
	if err != nil {
		return errors.New("private drive readback failed")
	}
	_, err = rt.rpc.MFReaddir(handle, 1)
	_ = rt.rpc.MMClose(handle)
	if err != nil {
		return errors.New("private drive readback failed")
	}
	if err := rt.provisionBackups(u); err != nil {
		return err
	}
	return rt.route(u, false)
}
func (rt *runtime) route(u *user, initializing bool) error {
	path := filepath.Join(rt.cfg.LeitherRoot, "lifeDrive.households.json")
	routes := map[string]any{"version": 1, "users": map[string]any{}}
	if bytes, err := os.ReadFile(path); err == nil {
		if json.Unmarshal(bytes, &routes) != nil {
			return errors.New("invalid household routes")
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return err
	}
	users, ok := routes["users"].(map[string]any)
	if !ok {
		return errors.New("invalid household routes")
	}
	users[u.AuthorityUID] = map[string]any{"user_id": u.ID, "drive_mid": u.DriveMID, "backup_mid": u.BackupMID, "identity_mid": u.IdentityMID, "private_right": rt.cfg.PrivateRight, "initializing": initializing}
	return atomicJSON(path, routes)
}
func (rt *runtime) identity(u *user) error {
	sid, err := rt.login(u)
	if err != nil {
		return err
	}
	bytes, err := json.Marshal(u)
	if err != nil {
		return err
	}
	handle, err := rt.rpc.MMOpen(sid, u.IdentityMID, "cur")
	if err != nil {
		return errors.New("identity MiMei unavailable")
	}
	written, err := rt.rpc.MFSetData(handle, bytes, 0)
	if err == nil && written != len(bytes) {
		err = errors.New("incomplete identity write")
	}
	if err == nil {
		err = rt.rpc.MFTruncate(handle, int64(len(bytes)))
	}
	_ = rt.rpc.MMClose(handle)
	if err != nil {
		return errors.New("identity write failed")
	}
	// The identity owns the avatar reference. MMAddRef retains/pins the DAG
	// internally, without the system-user-only IpfsPinAdd operation. Check cur
	// first so unrelated identity updates do not increment its reference count.
	if u.AvatarCID != "" {
		refs, refErr := rt.rpc.MMGetRef(sid, u.IdentityMID, "cur")
		if refErr != nil {
			return errors.New("identity avatar references unavailable")
		}
		if refs[u.AvatarCID] == 0 {
			if _, refErr = rt.rpc.MMAddRef(sid, u.IdentityMID, u.AvatarCID); refErr != nil {
				return errors.New("identity avatar reference failed")
			}
		}
	}
	if _, err = rt.rpc.MMBackup(sid, u.IdentityMID, "identity revision"); err != nil {
		return errors.New("identity commit failed")
	}
	handle, err = rt.rpc.MMOpen(sid, u.IdentityMID, "last")
	if err != nil {
		return errors.New("identity readback failed")
	}
	defer rt.rpc.MMClose(handle)
	read, err := rt.rpc.MFGetData(handle, 0, len(bytes))
	if err != nil || string(read) != string(bytes) {
		return errors.New("identity commit verification failed")
	}
	if err := rt.verifyPrivateRPC(u.IdentityMID, "last"); err != nil {
		return err
	}
	return nil
}
func (rt *runtime) entry(u *user, entry string, values map[string]string, chunk []byte) (map[string]any, error) {
	if catalogOperation(entry) {
		return rt.catalogEntry(u, entry, values)
	}
	if entry == "ipfs_pin" {
		return rt.pinSharedFile(u, values)
	}
	// Reads are answered from storage directly. Going through RunMApp meant
	// asking for the interpreter that the household_request waiting on this
	// call is already holding.
	if result, handled, err := rt.nativeRead(u, entry, values); handled {
		return result, err
	}
	// Writes too. Leaving these on RunMApp is what kept the interpreter
	// deadlocking after the reads were moved: the request holding it was waiting
	// for a call that needed it.
	if result, handled, err := rt.nativeWrite(u, entry, values, chunk); handled {
		return result, err
	}
	// Never fall back to RunMApp here: household_request is holding the
	// interpreter while it waits for this response. Unknown entries must fail
	// immediately, including any future allowlist addition without a handler.
	return nil, fmt.Errorf("operation %s is not available in household mode", entry)
}
func (rt *runtime) abort(u *user, a upload) {
	owner, err := storageUser(u, a.Area)
	if err != nil {
		return
	}
	_, _ = rt.entry(owner, "upload_abort", map[string]string{"upload_id": a.Handle, "scratch_mid": a.Scratch}, nil)
}
func normalize(v any) any {
	switch x := v.(type) {
	case map[any]any:
		m := map[string]any{}
		for k, v := range x {
			m[fmt.Sprint(k)] = normalize(v)
		}
		return m
	case map[string]any:
		m := map[string]any{}
		for k, v := range x {
			m[k] = normalize(v)
		}
		return m
	case []any:
		for i, v := range x {
			x[i] = normalize(v)
		}
		return x
	}
	return v
}
func str(m map[string]any, k string) string { v, _ := m[k].(string); return v }
func number(v any) int64 {
	switch x := v.(type) {
	case int:
		return int64(x)
	case int64:
		return x
	case uint64:
		return int64(x)
	case float64:
		return int64(x)
	}
	var n int64
	_, _ = fmt.Sscan(fmt.Sprint(v), &n)
	return n
}

func (rt *runtime) appVersion() string {
	if rt.cfg.AppVersion != "" {
		return rt.cfg.AppVersion
	}
	return "last"
}
