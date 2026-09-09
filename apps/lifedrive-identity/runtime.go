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
	"strings"
	"sync"
	"time"

	"github.com/hprose/hprose-golang/v3/rpc/core"
	rpchttp "github.com/hprose/hprose-golang/v3/rpc/http"
)

type loginReply struct {
	Sid string
	Uid string
}
type leitherRPC struct {
	LoginWithPPT func(string) (*loginReply, error)
	Logout       func(string, string) error
	GetVar       func(string, string, ...string) (any, error)
	MMCreate     func(string, string, string, string, byte, uint64) (string, error)
	MMOpen       func(string, string, string) (string, error)
	MMClose      func(string) error
	MMGetRight   func(string, string, string) (uint64, error)
	MFSetData    func(string, []byte, int64) (int, error)
	MFTruncate   func(string, int64) error
	MFGetData    func(string, int64, int) ([]byte, error)
	MFReaddir    func(string, int) (any, error)
	MMBackup     func(string, string, string, ...string) (string, error)
	RunMApp      func(string, map[string]string, []any) (any, error)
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
	RepoStat   func(string) (any, error)
	MMDelVers  func(string, string, ...string) (any, error)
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
	cfg config
	rpc leitherRPC
	// Guards `sessions` alone. Requests no longer hold the service lock across
	// a Leither call, so two of them can be logging in at the same time, and a
	// Go map does not survive that.
	sessionsMu sync.Mutex
	sessions   map[string]session
}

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
		return nil
	}
	if err := rt.command("mimei", "sync", "--mid", rt.cfg.AppID); err != nil {
		return errors.New("matching household application is not available on this node")
	}
	if !check() {
		return errors.New("install the matching LifeDrive household application before starting the identity service")
	}
	return nil
}

func newRuntime(cfg config) *runtime {
	rpchttp.RegisterTransport()
	client := core.NewClient(strings.TrimRight(cfg.Upstream, "/") + "/webapi/")
	client.Timeout = 45 * time.Second
	rt := &runtime{cfg: cfg, sessions: map[string]session{}}
	client.UseService(&rt.rpc)
	return rt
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
}

// forget drops a user's cached session, so the next call logs in afresh.
func (rt *runtime) forget(u *user) {
	rt.sessionsMu.Lock()
	delete(rt.sessions, u.ID)
	rt.sessionsMu.Unlock()
}

func (rt *runtime) login(u *user) (string, error) {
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
	rt.sessionsMu.Lock()
	rt.sessions[u.ID] = session{sid: result.Sid, expires: time.Now().Add(sessionLifetime)}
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
	_, err = rt.entry(u, "drive_open", nil, nil)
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
	users[u.AuthorityUID] = map[string]any{"user_id": u.ID, "drive_mid": u.DriveMID, "identity_mid": u.IdentityMID, "private_right": rt.cfg.PrivateRight, "initializing": initializing}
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
	sid, err := rt.login(u)
	if err != nil {
		return nil, err
	}
	req := map[string]string{}
	for k, v := range values {
		req[k] = v
	}
	req["aid"] = rt.cfg.AppID
	req["ver"] = rt.appVersion()
	req["api_version"] = "v1"
	req["sid"] = sid
	req["entry"] = entry
	args := []any{}
	if len(chunk) > 0 {
		args = append(args, chunk)
	}
	result, err := rt.rpc.RunMApp(entry, req, args)
	if err != nil {
		if core.IsTimeoutError(err) {
			// A timeout means the interpreter was busy -- this call is queued
			// behind the household_request that is waiting for it -- so the
			// entry never ran and this session is untouched. Dropping it threw
			// away a login that is still valid for the hour it was signed for,
			// and made the retry pay a fresh signppt and LoginWithPPT on the
			// one path already struggling. Only an authorization failure, which
			// the reply below reports, says a session has gone bad.
			return nil, fmt.Errorf("Leither %s timed out; retry to resume the pending operation", entry)
		}
		rt.forget(u)
		return nil, fmt.Errorf("Leither %s unavailable; retry with a fresh request", entry)
	}
	env, ok := normalize(result).(map[string]any)
	if !ok {
		return nil, errors.New("invalid Leither response")
	}
	if env["success"] != true {
		if e, ok := env["error"].(map[string]any); ok {
			code := str(e, "code")
			if strings.Contains(code, "auth") || strings.Contains(code, "permission") {
				rt.forget(u)
			}
			return nil, errors.New(code)
		}
		return nil, errors.New("Leither rejected operation")
	}
	data, ok := env["data"].(map[string]any)
	if !ok {
		return nil, errors.New("invalid Leither data")
	}
	return data, nil
}
func (rt *runtime) abort(u *user, a upload) {
	_, _ = rt.entry(u, "upload_abort", map[string]string{"upload_id": a.Handle, "scratch_mid": a.Scratch}, nil)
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
