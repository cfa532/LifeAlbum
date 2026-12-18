package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
)

type backupConnection struct {
	SSH            string `json:"ssh"`
	Port           int    `json:"local_port"`
	RemotePort     int    `json:"remote_port"`
	TokenFile      string `json:"token_file"`
	NodeID         string `json:"node_id"`
	UserID         string `json:"user_id"`
	ExternalTunnel bool   `json:"external_tunnel,omitempty"`
}
type backupProfile struct {
	Version      int              `json:"version"`
	ID           string           `json:"id"`
	Name         string           `json:"name"`
	App          string           `json:"app"`
	BundleID     string           `json:"bundle_id"`
	Owner        string           `json:"owner"`
	DBDir        string           `json:"db_dir"`
	Keys         string           `json:"keys"`
	ImageKey     string           `json:"image_key,omitempty"`
	PasswordFile string           `json:"password_file"`
	State        string           `json:"state"`
	Connection   backupConnection `json:"connection"`
	Legacy       bool             `json:"legacy,omitempty"`
	Enabled      bool             `json:"enabled"`
}

func setupRoot() string { h, _ := os.UserHomeDir(); return filepath.Join(h, ".config", "lepan-wechat") }
func profilePath(id string) (string, error) {
	if !validProfileID(id) {
		return "", errors.New("Choose a short profile name using letters, numbers or hyphens.")
	}
	return filepath.Join(setupRoot(), "profiles", id, "profile.json"), nil
}
func validProfileID(s string) bool {
	if len(s) < 1 || len(s) > 48 {
		return false
	}
	for _, c := range s {
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-') {
			return false
		}
	}
	return s[0] != '-'
}
func writePrivate(path string, b []byte) error {
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(path), ".setup-*")
	if err != nil {
		return err
	}
	temp := f.Name()
	defer os.Remove(temp)
	if err = f.Chmod(0600); err == nil {
		_, err = f.Write(b)
	}
	if err == nil {
		err = f.Sync()
	}
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(temp, path)
}
func loadProfile(id string) (backupProfile, error) {
	var p backupProfile
	path, err := profilePath(id)
	if err != nil {
		return p, err
	}
	b, err := os.ReadFile(path)
	if err != nil {
		return p, err
	}
	if json.Unmarshal(b, &p) != nil || p.Version != 1 || p.ID != id || p.Owner == "" || p.Connection.Port < 1024 || p.Connection.Port > 65535 {
		return p, errors.New("This backup profile needs setup again.")
	}
	return p, nil
}
func allProfiles() []backupProfile {
	paths, _ := filepath.Glob(filepath.Join(setupRoot(), "profiles", "*", "profile.json"))
	var out []backupProfile
	for _, path := range paths {
		if p, e := loadProfile(filepath.Base(filepath.Dir(path))); e == nil {
			out = append(out, p)
		}
	}
	return out
}
func cmdProfileBackup(args []string) error {
	if runtime.GOOS != "darwin" {
		return errors.New("Guided backup profiles currently require a Mac.")
	}
	f := newFlags("backup")
	id := f.String("profile", "", "backup profile")
	scheduled := f.Bool("scheduled", false, "honor the hourly schedule")
	if err := f.Parse(args); err != nil {
		return err
	}
	p, err := loadProfile(*id)
	if err != nil {
		return err
	}
	if !p.Enabled {
		fmt.Println("This Mac backup profile is paused.")
		return nil
	}
	// Manual requests use the same launchd job rather than starting a competing capture.
	manual := false
	if file, err := profilePath(p.ID); err == nil {
		marker := filepath.Join(filepath.Dir(file), "backup-now")
		if _, err = os.Stat(marker); err == nil {
			if err = os.Remove(marker); err != nil {
				return err
			}
			manual = true
		}
	}
	// No profile changes the shared phone switch or forces a capture while it is off.
	flags := []string{"-keys", p.Keys, "-dbdir", p.DBDir, "-owner", p.Owner, "-password-file", p.PasswordFile, "-state", p.State,
		"-endpoint", fmt.Sprintf("http://127.0.0.1:%d/chat-ingest", p.Connection.Port), "-token-file", p.Connection.TokenFile}
	if p.ImageKey != "" {
		flags = append(flags, "-image-key-file", p.ImageKey)
	}
	if *scheduled && !manual {
		flags = append(flags, "-scheduled")
	}
	return cmdChatPush(flags)
}
func bundledSetup() bool {
	exe, e := os.Executable()
	return e == nil && runtime.GOOS == "darwin" && strings.HasSuffix(filepath.Dir(exe), ".app/Contents/MacOS")
}
func plist(data any) ([]byte, error) {
	// plutil converts structured data, avoiding XML or shell interpolation of user input.
	b, e := json.Marshal(data)
	if e != nil {
		return nil, e
	}
	c := exec.Command("/usr/bin/plutil", "-convert", "xml1", "-o", "-", "-")
	c.Stdin = strings.NewReader(string(b))
	return c.Output()
}
func captureLabel(p backupProfile) string { return "com.inoku.wci-chat-push." + p.ID }
func tunnelLabel(p backupProfile) string {
	return fmt.Sprintf("com.inoku.wci-tunnel.%d", p.Connection.Port)
}
func installAgents(p backupProfile, exe string) error {
	h, _ := os.UserHomeDir()
	agents := filepath.Join(h, "Library", "LaunchAgents")
	logs := filepath.Join(h, "Library", "Logs", "WeChat Backup")
	if e := os.MkdirAll(logs, 0700); e != nil {
		return e
	}
	definitions := []map[string]any{}
	if !p.Connection.ExternalTunnel {
		definitions = append(definitions, map[string]any{"Label": tunnelLabel(p), "RunAtLoad": true, "KeepAlive": true, "ThrottleInterval": 30,
			"ProgramArguments": []string{"/usr/bin/ssh", "-N", "-T", "-C", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "ExitOnForwardFailure=yes", "-o", "ServerAliveInterval=60", "-o", "ServerAliveCountMax=3",
				"-L", fmt.Sprintf("127.0.0.1:%d:127.0.0.1:%d", p.Connection.Port, p.Connection.RemotePort), p.Connection.SSH},
			"StandardErrorPath": filepath.Join(logs, tunnelLabel(p)+".log")})
	}
	definitions = append(definitions, map[string]any{"Label": captureLabel(p), "AssociatedBundleIdentifiers": []string{"uk.inoku.wechat-ingester"},
		"EnvironmentVariables": map[string]string{"PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"},
		"ProgramArguments":     []string{exe, "backup", "--profile", p.ID, "--scheduled"}, "StartInterval": 60, "RunAtLoad": true, "ProcessType": "Background",
		"StandardOutPath": filepath.Join(logs, p.ID+".log"), "StandardErrorPath": filepath.Join(logs, p.ID+".log")})
	domain := fmt.Sprintf("gui/%d", os.Getuid())
	for _, d := range definitions {
		name := d["Label"].(string)
		path := filepath.Join(agents, name+".plist")
		b, e := plist(d)
		if e != nil {
			return e
		}
		if e = writePrivate(path, b); e != nil {
			return e
		}
		for _, key := range []string{"StandardOutPath", "StandardErrorPath"} {
			if log, ok := d[key].(string); ok {
				f, e := os.OpenFile(log, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0600)
				if e != nil {
					return e
				}
				f.Close()
				if e = os.Chmod(log, 0600); e != nil {
					return e
				}
			}
		}
		if exec.Command("/bin/launchctl", "print", domain+"/"+name).Run() == nil {
			// Existing profiles/connections keep running. A changed profile is read on the next scheduled invocation.
			continue
		}
		if e = exec.Command("/bin/launchctl", "bootstrap", domain, path).Run(); e != nil {
			return fmt.Errorf("Could not start automatic backup. Open WeChat Backup and retry setup.")
		}
	}
	return nil
}
