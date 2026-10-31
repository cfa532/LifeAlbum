// Package source locates the local WeChat desktop data container and the
// accounts inside it. Everything it reads is on the local filesystem; it never
// touches the network.
package source

import (
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
)

// Account is one logged-in WeChat identity with its on-disk layout.
type Account struct {
	WxID    string // e.g. "wxid_a8mlhnuaal1j22" (without the trailing _#### suffix)
	Dir     string // the account directory, e.g. ".../xwechat_files/wxid_..._9326"
	DBDir   string // <Dir>/db_storage: the encrypted SQLCipher databases
	MsgDir  string // <Dir>/msg: plaintext media (attach/file/video)
	Version string // WeChat version string if discoverable (e.g. "4.1.15.35")
}

// LoginDir is where the (separate) key-info database for this account lives.
func (a Account) LoginDir(containerRoot string) string {
	return filepath.Join(containerRoot, "all_users", "login", a.WxID)
}

// Container is the WeChat data root plus the accounts found under it.
type Container struct {
	Root     string
	Accounts []Account
}

var wxidDir = regexp.MustCompile(`^(wxid_[a-z0-9]+)(?:_[0-9a-f]+)?$`)
var versionRe = regexp.MustCompile(`\d+\.\d+\.\d+(?:\.\d+)?`)

// candidateRoots returns the per-OS locations WeChat 4.x uses for its data
// root, most likely first. These are returned regardless of whether they
// exist; Locate filters to those present.
func candidateRoots() []string {
	home, err := os.UserHomeDir()
	if err != nil {
		home = ""
	}
	switch runtime.GOOS {
	case "darwin":
		return []string{
			filepath.Join(home, "Library", "Containers", "com.tencent.xinWeChat",
				"Data", "Documents", "xwechat_files"),
		}
	case "windows":
		// WeChat 4.x defaults to Documents\xwechat_files; older 3.x used
		// "WeChat Files". The user may also have relocated it.
		return []string{
			filepath.Join(home, "Documents", "xwechat_files"),
			filepath.Join(home, "Documents", "WeChat Files"),
		}
	default:
		// Unsupported host for a live WeChat install, but a copied snapshot can
		// still be pointed at with Config.ContainerRoot.
		return nil
	}
}

// Locate finds the WeChat data root. If override is non-empty it is used
// directly; otherwise per-OS candidates are probed.
func Locate(override string) (*Container, error) {
	var root string
	if override != "" {
		root = override
	} else {
		for _, c := range candidateRoots() {
			if fi, err := os.Stat(c); err == nil && fi.IsDir() {
				root = c
				break
			}
		}
	}
	if root == "" {
		return nil, fmt.Errorf("source: no WeChat data root found for %s (pass an explicit path with -container)", runtime.GOOS)
	}

	accts, err := scanAccounts(root)
	if err != nil {
		return nil, err
	}
	return &Container{Root: root, Accounts: accts}, nil
}

// scanAccounts walks the data root for account directories that carry a
// db_storage folder.
func scanAccounts(root string) ([]Account, error) {
	entries, err := os.ReadDir(root)
	if err != nil {
		return nil, fmt.Errorf("source: reading data root %q: %w", root, err)
	}
	version := readVersion(root)

	var out []Account
	for _, e := range entries {
		if !e.IsDir() {
			continue
		}
		m := wxidDir.FindStringSubmatch(e.Name())
		if m == nil {
			continue
		}
		dir := filepath.Join(root, e.Name())
		dbDir := filepath.Join(dir, "db_storage")
		if fi, err := os.Stat(dbDir); err != nil || !fi.IsDir() {
			continue // not an active account layout
		}
		out = append(out, Account{
			WxID:    m[1],
			Dir:     dir,
			DBDir:   dbDir,
			MsgDir:  filepath.Join(dir, "msg"),
			Version: version,
		})
	}
	return out, nil
}

// readVersion best-effort reads the WeChat version from all_users/whatsnew.dat,
// which carries a version token amid some binary bytes.
func readVersion(root string) string {
	b, err := os.ReadFile(filepath.Join(root, "all_users", "whatsnew.dat"))
	if err != nil {
		return ""
	}
	return versionRe.FindString(string(b))
}

// Select returns the account matching cfgAccount, or the sole account if
// cfgAccount is empty. It errors when the choice is ambiguous.
func (c *Container) Select(wxid string) (Account, error) {
	if len(c.Accounts) == 0 {
		return Account{}, fmt.Errorf("source: no accounts under %q", c.Root)
	}
	if wxid == "" {
		if len(c.Accounts) == 1 {
			return c.Accounts[0], nil
		}
		var names []string
		for _, a := range c.Accounts {
			names = append(names, a.WxID)
		}
		return Account{}, fmt.Errorf("source: multiple accounts, choose one with -account: %s", strings.Join(names, ", "))
	}
	for _, a := range c.Accounts {
		if a.WxID == wxid {
			return a, nil
		}
	}
	return Account{}, fmt.Errorf("source: account %q not found under %q", wxid, c.Root)
}
