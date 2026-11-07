package main

import (
	"bufio"
	"context"
	"crypto/sha256"
	_ "embed"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"time"

	"wechat-ingester/internal/chatarchive"
	"wechat-ingester/internal/source"
	"wechat-ingester/internal/wechat"
)

//go:embed scripts/setup-node.py
var nodeSetupScript string
var setupCancelled = errors.New("setup cancelled")

func apple(script string, args ...string) (string, error) {
	script = "use scripting additions\n" + script
	c := exec.Command("/usr/bin/osascript", append([]string{"-e", script, "--"}, args...)...)
	b, e := c.Output()
	if e != nil {
		if x, ok := e.(*exec.ExitError); ok && strings.Contains(string(x.Stderr), "-128") {
			return "", setupCancelled
		}
		return "", errors.New("The setup window could not be opened.")
	}
	return strings.TrimSuffix(string(b), "\n"), nil
}
func setupMessage(text string) error {
	_, e := apple(`on run argv
 tell current application to activate
 display dialog (item 1 of argv) with title "WeChat Backup" buttons {"OK"} default button "OK"
end run`, text)
	return e
}
func setupText(prompt, initial string, hidden bool) (string, error) {
	flag := "no"
	if hidden {
		flag = "yes"
	}
	return apple(`on run argv
 tell current application to activate
 if item 3 of argv is "yes" then
 set answer to display dialog (item 1 of argv) with title "WeChat Backup" default answer (item 2 of argv) with hidden answer buttons {"Cancel", "Continue"} default button "Continue" cancel button "Cancel"
 else
 set answer to display dialog (item 1 of argv) with title "WeChat Backup" default answer (item 2 of argv) buttons {"Cancel", "Continue"} default button "Continue" cancel button "Cancel"
 end if
 return text returned of answer
end run`, prompt, initial, flag)
}
func setupChoice(prompt string, choices []string) (string, error) {
	return apple(`on run argv
 tell current application to activate
 set picked to choose from list (items 2 thru -1 of argv) with title "WeChat Backup" with prompt (item 1 of argv) default items {item 2 of argv}
 if picked is false then error number -128
 return item 1 of picked
end run`, append([]string{prompt}, choices...)...)
}
func setupFile(prompt string) (string, error) {
	return apple(`on run argv
 tell current application to activate
 return POSIX path of (choose file with prompt (item 1 of argv))
end run`, prompt)
}
func cmdSetup(args []string) error {
	if runtime.GOOS != "darwin" {
		return errors.New("The guided installer currently requires macOS.")
	}
	if len(args) != 0 {
		return errors.New("Open WeChat Backup without extra setup options.")
	}
	e := setupWizard()
	if errors.Is(e, setupCancelled) {
		return nil
	}
	if e != nil {
		_ = setupMessage(e.Error() + "\n\nSaved backups and passwords have been kept.")
	}
	return e
}
func installedSetupExecutable() (string, error) {
	exe, e := os.Executable()
	if e != nil {
		return "", e
	}
	bundle := filepath.Dir(filepath.Dir(filepath.Dir(exe)))
	if filepath.Ext(bundle) != ".app" {
		return "", errors.New("Open the signed WeChat Backup app to install. A standalone command cannot install the app.")
	}
	if e = exec.Command("/usr/bin/codesign", "--verify", "--deep", "--strict", bundle).Run(); e != nil {
		return "", errors.New("The app signature could not be verified. Obtain a signed WeChat Backup app from your installer.")
	}
	team := signingTeam(bundle)
	if team == "" {
		return "", errors.New("Use a Developer ID-signed WeChat Backup app from your installer.")
	}
	h, _ := os.UserHomeDir()
	destination := filepath.Join(h, "Applications", "WeChat Backup.app")
	if samePath(bundle, destination) {
		return exe, nil
	}
	choice, e := setupChoice("Install WeChat Backup in your Applications folder? Existing backup data and passwords will be kept.", []string{"Install", "Cancel"})
	if e != nil {
		return "", e
	}
	if choice != "Install" {
		return "", setupCancelled
	}
	if e = os.MkdirAll(filepath.Dir(destination), 0755); e != nil {
		return "", e
	}
	stage, e := os.MkdirTemp(filepath.Dir(destination), ".wechat-install-")
	if e != nil {
		return "", e
	}
	defer os.RemoveAll(stage)
	staged := filepath.Join(stage, "WeChat Backup.app")
	if e = exec.Command("/usr/bin/ditto", bundle, staged).Run(); e != nil {
		return "", errors.New("Could not copy WeChat Backup to Applications.")
	}
	if e = exec.Command("/usr/bin/codesign", "--verify", "--deep", "--strict", staged).Run(); e != nil {
		return "", errors.New("The installed app could not be verified.")
	}
	if _, e = os.Stat(destination); e == nil {
		if signingTeam(destination) != team {
			return "", errors.New("The update must use the same signing identity as the installed WeChat Backup app. The installed app was left unchanged.")
		}
		backup := destination + ".previous-" + time.Now().Format("20060102-150405")
		if e = os.Rename(destination, backup); e != nil {
			return "", e
		}
		if e = os.Rename(staged, destination); e != nil {
			_ = os.Rename(backup, destination)
			return "", e
		}
	} else if os.IsNotExist(e) {
		if e = os.Rename(staged, destination); e != nil {
			return "", e
		}
	} else {
		return "", e
	}
	// Reopen from the stable location before requesting access to either WeChat container.
	if e = exec.Command("/usr/bin/open", destination).Run(); e != nil {
		return "", e
	}
	return "", setupCancelled
}

func signingTeam(bundle string) string {
	data, err := exec.Command("/usr/bin/codesign", "-d", "--verbose=4", bundle).CombinedOutput()
	if err != nil {
		return ""
	}
	for _, line := range strings.Split(string(data), "\n") {
		if strings.HasPrefix(line, "TeamIdentifier=") {
			value := strings.TrimPrefix(line, "TeamIdentifier=")
			if len(value) == 10 && value != "(not set)" {
				return value
			}
		}
	}
	return ""
}
func samePath(a, b string) bool {
	x, e := filepath.EvalSymlinks(a)
	if e != nil {
		x = a
	}
	y, e := filepath.EvalSymlinks(b)
	if e != nil {
		y = b
	}
	return filepath.Clean(x) == filepath.Clean(y)
}
func setupWizard() error {
	exe, e := installedSetupExecutable()
	if e != nil {
		return e
	}
	profiles := allProfiles()
	choices := []string{"Add a backup account"}
	for _, p := range profiles {
		choices = append(choices, p.Name+" ("+p.ID+")")
	}
	selected, e := setupChoice("Each WeChat app can have its own backup. Phones signed into the same LePan account can read all its archives.", choices)
	if e != nil {
		return e
	}
	for _, p := range profiles {
		if selected == p.Name+" ("+p.ID+")" {
			return manageProfile(p, exe)
		}
	}
	apps := map[string]string{}
	for _, base := range []string{"/Applications", filepath.Join(os.Getenv("HOME"), "Applications")} {
		found, _ := filepath.Glob(filepath.Join(base, "*.app"))
		for _, app := range found {
			if !strings.HasPrefix(strings.ToLower(filepath.Base(app)), "wechat") {
				continue
			}
			b, e := exec.Command("/usr/bin/plutil", "-extract", "CFBundleIdentifier", "raw", "-o", "-", filepath.Join(app, "Contents", "Info.plist")).Output()
			id := strings.TrimSpace(string(b))
			if e == nil && strings.HasPrefix(id, "com.tencent.xinWeChat") {
				apps[app] = id
			}
		}
	}
	var names []string
	for path := range apps {
		names = append(names, path)
	}
	if len(names) == 0 {
		return errors.New("Install WeChat on this Mac and sign in, then open WeChat Backup again.")
	}
	// Sort the chooser so WeChat and WeChat2 appear consistently.
	sortStrings(names)
	app, e := setupChoice("Which WeChat app should this backup read?", names)
	if e != nil {
		return e
	}
	h, _ := os.UserHomeDir()
	root := filepath.Join(h, "Library", "Containers", apps[app], "Data", "Documents", "xwechat_files")
	container, e := source.Locate(root)
	if e != nil || len(container.Accounts) == 0 {
		_ = setupMessage("Allow WeChat Backup to read " + strings.TrimSuffix(filepath.Base(app), ".app") + " in System Settings → Privacy & Security → Files & Folders, then reopen setup. Sign into this WeChat app at least once first.")
		_ = exec.Command("/usr/bin/open", "-a", "System Settings").Run()
		return setupCancelled
	}
	accounts := map[string]source.Account{}
	names = nil
	for _, a := range container.Accounts {
		label := a.WxID + " — " + filepath.Base(a.Dir)
		names = append(names, label)
		accounts[label] = a
	}
	accountName, e := setupChoice("Choose the WeChat account to back up.", names)
	if e != nil {
		return e
	}
	account := accounts[accountName]
	name, e := setupText("Name this backup. For example: WeChat or WeChat2.", strings.TrimSuffix(filepath.Base(app), ".app"), false)
	if e != nil {
		return e
	}
	if strings.TrimSpace(name) == "" {
		return errors.New("Give this backup a name so you can recognize it.")
	}
	id := profileSlug(name)
	path, e := profilePath(id)
	if e != nil {
		return e
	}
	if _, e = os.Stat(path); e == nil {
		return errors.New("That backup name is already in use. Select it in the first window to manage it, or choose another name.")
	}
	for _, p := range profiles {
		if samePath(p.DBDir, account.DBDir) || p.Owner == account.WxID {
			return errors.New("This WeChat account already has a backup profile. Manage that profile instead of creating a second archive.")
		}
	}
	dir := filepath.Dir(path)
	if e = os.MkdirAll(filepath.Dir(dir), 0700); e != nil {
		return e
	}
	if e = os.Mkdir(dir, 0700); e != nil {
		return errors.New("A setup folder already exists for that name. Choose another name or restore the saved profile; its files were not changed.")
	}
	// Only this newly created, never-run setup folder is removed on cancellation.
	defer func() {
		if _, e := os.Stat(path); os.IsNotExist(e) {
			_ = os.RemoveAll(dir)
		}
	}()
	p := backupProfile{Version: 1, ID: id, Name: name, App: app, BundleID: apps[app], Owner: account.WxID, DBDir: account.DBDir, State: filepath.Join(dir, "archive"), PasswordFile: filepath.Join(dir, "password")}
	legacy := legacySettings()
	if legacy["WCI_OWNER"] == p.Owner {
		p.Legacy = true
		p.State = valueOr(legacy["WCI_STATE"], filepath.Join(h, ".lifealbum-wechat", "chat"))
		p.PasswordFile = valueOr(legacy["WCI_PASSWORD_FILE"], filepath.Join(h, ".wci-chat-password"))
		if _, e = os.Stat(p.PasswordFile); e != nil {
			return errors.New("The original backup password file is missing. Restore it before importing this backup; do not create a replacement password.")
		}
	}
	keys := valueOr(legacy["WCI_KEYS"], filepath.Join(h, ".config", "wxcli", "config.json"))
	if e = accountKeys(keys, p.DBDir); e != nil {
		if e = setupMessage("Choose the saved WeChat access file for this account. If one has not been prepared yet, use your local WeChat key helper first. Setup does not change Mac security settings or acquire keys automatically."); e != nil {
			return e
		}
		keys, e = setupFile("Choose the saved WeChat key file (config.json) for this account.")
		if e != nil {
			return e
		}
		if e = accountKeys(keys, p.DBDir); e != nil {
			return e
		}
	}
	data, e := os.ReadFile(keys)
	if e != nil {
		return e
	}
	p.Keys = filepath.Join(dir, "keys.json")
	if e = writePrivate(p.Keys, data); e != nil {
		return e
	}
	if !p.Legacy {
		password, e := setupText("Choose a chat backup password for "+p.Name+". Keep it in your password manager. Both phones use this password to unlock this archive.", "", true)
		if e != nil {
			return e
		}
		if strings.TrimSpace(password) == "" || strings.ContainsAny(password, "\r\n") {
			return errors.New("Use a non-empty backup password on one line.")
		}
		confirm, e := setupText("Enter the same chat backup password again.", "", true)
		if e != nil {
			return e
		}
		if password != confirm {
			return errors.New("The passwords did not match. Please start setup again.")
		}
		if _, e = os.Stat(p.PasswordFile); e == nil {
			return errors.New("A password from an unfinished setup already exists. Manage or restore that setup rather than replacing its password.")
		}
		if e = writePrivate(p.PasswordFile, []byte(password+"\n")); e != nil {
			return e
		}
	}
	image, e := setupChoice("Do you have a separate image key file for this account? It enables viewable previews of WeChat's encrypted photos. Originals are kept without it.", []string{"Skip for now", "Choose image key file"})
	if e != nil {
		return e
	}
	if image == "Choose image key file" {
		file, e := setupFile("Choose this account's image-key.json.")
		if e != nil {
			return e
		}
		if _, e = wechat.LoadImageKey(file); e != nil {
			return errors.New("That image key file is not valid for import.")
		}
		data, e := os.ReadFile(file)
		if e != nil {
			return e
		}
		p.ImageKey = filepath.Join(dir, "image-key.json")
		if e = writePrivate(p.ImageKey, data); e != nil {
			return e
		}
	} else if p.Legacy {
		old := filepath.Join(p.State, chatAccountFolder(p.Owner), "image-key.json")
		if _, e = os.Stat(old); e == nil {
			p.ImageKey = old
		}
	}
	connection, e := chooseConnection(profiles, legacy, dir)
	if e != nil {
		return e
	}
	p.Connection = connection
	return finishProfile(p, exe, path)
}

func sortStrings(values []string)           { sort.Strings(values) }
func chatAccountFolder(owner string) string { return chatarchive.AccountFolder("WeChat", owner) }
func valueOr(value, fallback string) string {
	if value != "" {
		return value
	}
	return fallback
}
func profileSlug(name string) string {
	var b strings.Builder
	for _, r := range strings.ToLower(strings.TrimSpace(name)) {
		if r >= 'a' && r <= 'z' || r >= '0' && r <= '9' {
			b.WriteRune(r)
		} else if r == '-' || r == ' ' || r == '_' {
			b.WriteByte('-')
		}
	}
	value := strings.Trim(b.String(), "-")
	if value == "" || len(value) > 48 {
		sum := sha256.Sum256([]byte(name))
		value = "profile-" + hex.EncodeToString(sum[:6])
	}
	return value
}
func accountKeys(path, dbdir string) error {
	keys, e := wechat.LoadKeyMap(path)
	if e != nil {
		return errors.New("The saved access file is missing or unreadable. Import this WeChat account's key file to continue.")
	}
	found := false
	e = filepath.WalkDir(dbdir, func(path string, item os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if item.IsDir() || filepath.Ext(path) != ".db" || (!strings.HasPrefix(item.Name(), "message_") && item.Name() != "contact.db") {
			return nil
		}
		f, e := os.Open(path)
		if e != nil {
			return e
		}
		salt := make([]byte, 16)
		_, e = io.ReadFull(f, salt)
		f.Close()
		if e != nil {
			return e
		}
		if string(salt) != "SQLite format 3\x00" {
			if _, ok := keys[hex.EncodeToString(salt)]; !ok {
				return errors.New("missing account key")
			}
		}
		found = true
		return nil
	})
	if e != nil || !found {
		return errors.New("The access file does not match this WeChat history, or macOS has not allowed access. Check this app's permission and choose the matching key file.")
	}
	return nil
}

// Import only literal legacy assignments. Never execute shell configuration.
func legacySettings() map[string]string {
	h, _ := os.UserHomeDir()
	f, e := os.Open(filepath.Join(h, ".wci-chat.env"))
	out := map[string]string{}
	if e != nil {
		return out
	}
	defer f.Close()
	s := bufio.NewScanner(f)
	for s.Scan() {
		line := strings.TrimSpace(s.Text())
		if strings.HasPrefix(line, "#") {
			continue
		}
		line = strings.TrimPrefix(line, "export ")
		k, v, ok := strings.Cut(line, "=")
		k = strings.TrimSpace(k)
		v = strings.TrimSpace(v)
		if !ok || !strings.HasPrefix(k, "WCI_") {
			continue
		}
		if len(v) >= 2 && v[0] == '\'' && v[len(v)-1] == '\'' {
			v = v[1 : len(v)-1]
			if strings.ContainsRune(v, '\'') {
				continue
			}
		} else {
			if strings.HasPrefix(v, "\"") {
				decoded, e := strconv.Unquote(v)
				if e != nil {
					continue
				}
				v = decoded
			}
			v = strings.ReplaceAll(strings.ReplaceAll(v, "${HOME}", h), "$HOME", h)
			if strings.ContainsAny(v, "$`\n\r;|&<>") {
				continue
			}
		}
		out[k] = v
	}
	return out
}
func legacyConnection(values map[string]string) (backupConnection, []byte, error) {
	var c backupConnection
	endpoint := valueOr(values["WCI_ENDPOINT"], "http://127.0.0.1:18787/chat-ingest")
	u, e := url.Parse(endpoint)
	if e != nil || u.Scheme != "http" || (u.Hostname() != "127.0.0.1" && u.Hostname() != "localhost") {
		return c, nil, errors.New("The existing connection must use a private Mac tunnel.")
	}
	c.Port, e = strconv.Atoi(u.Port())
	if e != nil || c.Port < 1024 || c.Port > 65535 {
		return c, nil, errors.New("The existing connection has an invalid local port.")
	}
	c.RemotePort = 8787
	token := []byte(strings.TrimSpace(values["WCI_TOKEN"]))
	if file := values["WCI_TOKEN_FILE"]; file != "" {
		token, e = os.ReadFile(file)
		if e != nil {
			return c, nil, e
		}
	}
	if len(strings.TrimSpace(string(token))) == 0 {
		return c, nil, errors.New("No saved connection is available.")
	}
	h, _ := os.UserHomeDir()
	agent := filepath.Join(h, "Library", "LaunchAgents", "com.inoku.wci-tunnel.plist")
	if b, e := exec.Command("/usr/bin/plutil", "-convert", "json", "-o", "-", agent).Output(); e == nil {
		var d struct{ ProgramArguments []string }
		if json.Unmarshal(b, &d) == nil && len(d.ProgramArguments) > 0 {
			c.SSH = d.ProgramArguments[len(d.ProgramArguments)-1]
			c.ExternalTunnel = exec.Command("/bin/launchctl", "print", fmt.Sprintf("gui/%d/com.inoku.wci-tunnel", os.Getuid())).Run() == nil
		}
	}
	return c, token, nil
}
func validSSH(s string) bool {
	if len(s) < 1 || len(s) > 253 || strings.HasPrefix(s, "-") {
		return false
	}
	for _, c := range s {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || strings.ContainsRune("@._-:[]", c)) {
			return false
		}
	}
	return true
}
func freeLocalPort() (int, error) {
	listener, e := net.Listen("tcp", "127.0.0.1:0")
	if e != nil {
		return 0, e
	}
	defer listener.Close()
	return listener.Addr().(*net.TCPAddr).Port, nil
}
func chooseConnection(profiles []backupProfile, legacy map[string]string, dir string) (backupConnection, error) {
	choices := []string{}
	known := map[string]backupConnection{}
	seen := map[int]bool{}
	for _, p := range profiles {
		if !seen[p.Connection.Port] {
			name := "Use the LePan connection from " + p.Name
			choices = append(choices, name)
			known[name] = p.Connection
			seen[p.Connection.Port] = true
		}
	}
	old, token, oldErr := legacyConnection(legacy)
	if oldErr == nil && !seen[old.Port] {
		choices = append(choices, "Use the existing WeChat connection")
	}
	choices = append(choices, "Connect to a LePan node")
	choice, e := setupChoice("Where should this account's archive go? Choose the existing connection to make both archives visible to the same LePan account.", choices)
	if e != nil {
		return backupConnection{}, e
	}
	if c, ok := known[choice]; ok {
		return c, nil
	}
	if choice == "Use the existing WeChat connection" {
		if !old.ExternalTunnel {
			old.SSH, e = setupText("Enter your LePan node's SSH connection name or user@address. Your existing WeChat backup will keep its connection.", old.SSH, false)
			if e != nil {
				return old, e
			}
			if !validSSH(old.SSH) {
				return old, errors.New("Enter an SSH connection name or user@address without spaces or options.")
			}
			if e = exec.Command("/usr/bin/ssh", "-T", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=8", old.SSH, "true").Run(); e != nil {
				return old, errors.New("Connect to this node once in Terminal to approve its host and set up SSH sign-in, then retry setup.")
			}
			old.Port, e = freeLocalPort()
			if e != nil {
				return old, e
			}
		}
		old.TokenFile = filepath.Join(dir, "receiver-token")
		if e = writePrivate(old.TokenFile, token); e != nil {
			return old, e
		}
		return old, nil
	}
	return newConnection(dir)
}
func newConnection(dir string) (backupConnection, error) {
	var c backupConnection
	var e error
	c.SSH, e = setupText("Enter your LePan node's SSH connection name or user@address.", "", false)
	if e != nil {
		return c, e
	}
	if !validSSH(c.SSH) {
		return c, errors.New("Enter an SSH connection name or user@address without spaces or options.")
	}
	file, e := setupFile("On your phone, open LePan → Settings → My devices, add a device and save its invitation on this Mac. Choose that invitation file.")
	if e != nil {
		return c, e
	}
	invitation, e := os.ReadFile(file)
	if e != nil {
		return c, e
	}
	if len(invitation) > 128*1024 {
		return c, errors.New("Choose a LePan device invitation file.")
	}
	var inv map[string]any
	if json.Unmarshal(invitation, &inv) != nil || inv["type"] != "lifedrive-user-identity" {
		return c, errors.New("Choose a device invitation from My devices, not a login or identity file.")
	}
	c.Port, e = freeLocalPort()
	if e != nil {
		return c, e
	}
	request, _ := json.Marshal(map[string]any{"invitation": inv})
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Minute)
	defer cancel()
	quoted := "'" + strings.ReplaceAll(nodeSetupScript, "'", "'\\''") + "'"
	command := exec.CommandContext(ctx, "/usr/bin/ssh", "-T", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=8", c.SSH, "python3 -c "+quoted)
	command.Stdin = strings.NewReader(string(request))
	output, e := command.StdoutPipe()
	if e != nil {
		return c, e
	}
	// No token, invitation or node configuration is written to a setup log.
	if e = command.Start(); e != nil {
		return c, errors.New("Could not connect to the LePan node.")
	}
	defer func() {
		if command.ProcessState == nil {
			cancel()
			_ = command.Wait()
		}
	}()
	decoder := json.NewDecoder(io.LimitReader(output, 128*1024))
	connected := false
	for {
		var event struct {
			Type    string `json:"type"`
			Code    string `json:"code"`
			Message string `json:"message"`
			NodeID  string `json:"node_id"`
			UserID  string `json:"user_id"`
			Port    int    `json:"remote_port"`
			Token   string `json:"token"`
		}
		e = decoder.Decode(&event)
		if e == io.EOF {
			break
		}
		if e != nil {
			return c, errors.New("The node setup connection was interrupted. Saved enrollment credentials were kept.")
		}
		switch event.Type {
		case "approval":
			if e = setupMessage("On your phone, approve WeChat backup only if this verification code matches:\n\n" + event.Code + "\n\nAfter approval, click OK to continue."); e != nil {
				return c, e
			}
		case "error":
			return c, errors.New(event.Message)
		case "connected":
			if event.NodeID != inv["node_id"] || event.UserID != inv["user_id"] || event.Port < 1024 || event.Port > 65535 || len(event.Token) < 16 || len(event.Token) > 1024 {
				return c, errors.New("The node did not return the expected backup connection.")
			}
			c.NodeID = event.NodeID
			c.UserID = event.UserID
			c.RemotePort = event.Port
			c.TokenFile = filepath.Join(dir, "receiver-token")
			if e = writePrivate(c.TokenFile, []byte(event.Token+"\n")); e != nil {
				return c, e
			}
			connected = true
		}
	}
	if e = command.Wait(); e != nil || !connected {
		return c, errors.New("Could not finish node setup. Connect to this node once in Terminal to approve its host and set up SSH sign-in, then retry.")
	}
	return c, nil
}
func saveProfile(p backupProfile) error {
	path, e := profilePath(p.ID)
	if e != nil {
		return e
	}
	data, e := json.MarshalIndent(p, "", "  ")
	if e != nil {
		return e
	}
	return writePrivate(path, data)
}
func finishProfile(p backupProfile, exe, path string) error {
	p.Enabled = false
	if e := saveProfile(p); e != nil {
		return e
	}
	// Start the connection first; the capture task remains paused until the user chooses to enable it.
	if e := installAgents(p, exe); e != nil {
		return e
	}
	endpoint := fmt.Sprintf("http://127.0.0.1:%d/chat-ingest", p.Connection.Port)
	token, e := os.ReadFile(p.Connection.TokenFile)
	if e != nil {
		return e
	}
	ready := false
	for attempt := 0; attempt < 12; attempt++ {
		if e = probeBackupConnection(endpoint, strings.TrimSpace(string(token))); e == nil {
			ready = true
			break
		}
		time.Sleep(time.Second)
	}
	if !ready {
		return errors.New("The profile is saved, but its LePan connection is not ready. Open WeChat Backup and choose Resume to retry; existing backups were left running.")
	}
	answer, e := setupChoice("Setup is ready for "+p.Name+". Enable its hourly backup on this Mac? It will still wait for Back up WeChat to be on in LePan. That phone switch is shared by all devices of the same user.", []string{"Keep this backup paused", "Enable automatic backup"})
	if e != nil {
		return e
	}
	if answer == "Enable automatic backup" {
		if e = enableProfile(&p); e != nil {
			return e
		}
	}
	return setupMessage(p.Name + " is configured.\n\nOn either phone, open LePan → Synced → WeChat. Both phones can see both accounts' archives. The phone backup switch has not been changed.\n\nKeep this Mac awake and logged in. Check Last backup on the phone after a capture finishes. Open WeChat Backup again to manage each profile.")
}
func manageProfile(p backupProfile, exe string) error {
	state := "paused"
	if p.Enabled {
		state = "enabled"
	}
	action, e := setupChoice(p.Name+" is "+state+". Changes here affect only this Mac profile; the shared phone switch is not changed.", []string{"Resume automatic backup", "Pause this backup", "Back up now", "Update access file", "Add or update image key"})
	if e != nil {
		return e
	}
	switch action {
	case "Resume automatic backup":
		if e = enableProfile(&p); e != nil {
			return e
		}
		if e = installAgents(p, exe); e != nil {
			return e
		}
	case "Pause this backup":
		p.Enabled = false
		if e = saveProfile(p); e != nil {
			return e
		}
		return setupMessage("This profile is paused. Other WeChat backups and saved archives are unchanged. A capture already running may finish.")
	case "Back up now":
		if !p.Enabled {
			return setupMessage("This profile is paused. Choose Resume automatic backup first. The phone's Back up WeChat switch must also be on.")
		}
		file, err := profilePath(p.ID)
		if err != nil {
			return err
		}
		if err = writePrivate(filepath.Join(filepath.Dir(file), "backup-now"), nil); err != nil {
			return err
		}
	case "Add or update image key":
		file, err := setupFile("Choose this account's image-key.json.")
		if err != nil {
			return err
		}
		if _, err = wechat.LoadImageKey(file); err != nil {
			return errors.New("Choose a valid owner-only image key file for this account.")
		}
		data, err := os.ReadFile(file)
		if err != nil {
			return err
		}
		profile, err := profilePath(p.ID)
		if err != nil {
			return err
		}
		p.ImageKey = filepath.Join(filepath.Dir(profile), "image-key.json")
		if err = writePrivate(p.ImageKey, data); err != nil {
			return err
		}
		if err = saveProfile(p); err != nil {
			return err
		}
		return setupMessage("Image key saved. The next backup can create photo previews. Existing history and passwords are unchanged.")
	case "Update access file":
		file, e := setupFile("Choose the updated WeChat key file for " + p.Name + ".")
		if e != nil {
			return e
		}
		if e = accountKeys(file, p.DBDir); e != nil {
			return e
		}
		old, _ := wechat.LoadKeyMap(p.Keys)
		newKeys, e := wechat.LoadKeyMap(file)
		if e != nil {
			return e
		}
		if old == nil {
			old = map[string][]byte{}
		}
		for salt, key := range newKeys {
			old[salt] = key
		}
		encoded := map[string]string{}
		for salt, key := range old {
			encoded[salt] = hex.EncodeToString(key)
		}
		data, _ := json.Marshal(map[string]any{"keys": encoded})
		if e = writePrivate(p.Keys, data); e != nil {
			return e
		}
		return setupMessage("Access updated. The backup password, archive and other profiles are unchanged.")
	}
	if e = exec.Command("/bin/launchctl", "kickstart", fmt.Sprintf("gui/%d/%s", os.Getuid(), captureLabel(p))).Run(); e != nil {
		return setupMessage("The backup may already be running. Check Last backup in LePan after it finishes.")
	}
	return setupMessage("Backup is scheduled. It will run when this profile and the shared Back up WeChat switch are both on.")
}

func probeBackupConnection(endpoint, token string) error {
	request, e := http.NewRequest(http.MethodGet, strings.TrimSuffix(endpoint, "/chat-ingest")+"/chat-control", nil)
	if e != nil {
		return e
	}
	request.Header.Set("Authorization", "Bearer "+token)
	response, e := (&http.Client{Timeout: 2 * time.Second}).Do(request)
	if e != nil {
		return e
	}
	defer response.Body.Close()
	if response.StatusCode != 200 {
		return errors.New("The backup connection was refused.")
	}
	var value struct {
		OK     bool  `json:"ok"`
		Backup *bool `json:"backup"`
	}
	if e = json.NewDecoder(io.LimitReader(response.Body, 65536)).Decode(&value); e != nil || !value.OK || value.Backup == nil {
		return errors.New("The backup receiver needs an update.")
	}
	return nil
}
func enableProfile(p *backupProfile) error {
	rollback := func() {}
	if p.Legacy {
		h, _ := os.UserHomeDir()
		file := filepath.Join(h, "Library", "LaunchAgents", "com.inoku.wci-chat-push.plist")
		service := fmt.Sprintf("gui/%d/com.inoku.wci-chat-push", os.Getuid())
		loaded := false
		if status, e := exec.Command("/bin/launchctl", "print", service).Output(); e == nil {
			loaded = true
			if strings.Contains(string(status), "state = running") {
				return errors.New("The existing backup is running. This profile stays paused until that capture finishes. Other profiles can be set up independently.")
			}
		}
		backup := ""
		if _, e := os.Stat(file); e == nil {
			backup = file + ".previous-" + time.Now().Format("20060102-150405")
			if e = os.Rename(file, backup); e != nil {
				return e
			}
		}
		rollback = func() {
			if backup != "" {
				_ = os.Rename(backup, file)
			}
			if loaded {
				_ = exec.Command("/bin/launchctl", "bootstrap", fmt.Sprintf("gui/%d", os.Getuid()), file).Run()
			}
		}
		if loaded {
			if e := exec.Command("/bin/launchctl", "bootout", service).Run(); e != nil {
				rollback()
				return errors.New("Could not replace the old backup schedule. The new profile stays paused.")
			}
		}
	}
	p.Enabled = true
	p.Legacy = false
	if e := saveProfile(*p); e != nil {
		p.Enabled = false
		rollback()
		return e
	}
	return nil
}
