// The distributable node receiver accepts encrypted archives only. It imports
// no WeChat database reader, key extraction, media decoder, or capture pipeline.
package main

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"wechat-ingester/internal/chatarchive"
	"wechat-ingester/internal/lifedrive"
	"wechat-ingester/internal/transport"
)

type config struct {
	Addr      string `json:"addr"`
	Device    string `json:"device"`
	TokenFile string `json:"token_file"`
	Tmp       string `json:"tmp"`
}

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, "WeChat receiver:", err)
		os.Exit(1)
	}
}
func run() error {
	file := flag.String("config", "", "private receiver configuration")
	configure := flag.Bool("configure", false, "save receiver setup for LifeDrive to manage")
	invitation := flag.String("invitation", "", "phone invitation to enroll the receiver during configuration")
	device := flag.String("device", "", "existing enrolled device file, or where to save a new enrollment")
	tokenFile := flag.String("token-file", "", "shared token file (created privately if absent)")
	identity := flag.String("identity", "http://127.0.0.1:4811", "local LifeDrive identity endpoint for enrollment")
	node := flag.String("node", "", "expected node identity supplied by LifeDrive")
	parent := flag.Bool("parent-stdin", false, "stop when the managing LifeDrive process exits")
	flag.Parse()
	if *file == "" || !filepath.IsAbs(*file) {
		return errors.New("an absolute -config path is required")
	}
	if *configure {
		if *device == "" {
			*device = filepath.Join(filepath.Dir(*file), "wechat-device.json")
		}
		if *tokenFile == "" {
			*tokenFile = filepath.Join(filepath.Dir(*file), "wechat-token")
		}
		var err error
		*device, err = filepath.Abs(*device)
		if err != nil {
			return err
		}
		*tokenFile, err = filepath.Abs(*tokenFile)
		if err != nil {
			return err
		}
		if err := os.MkdirAll(filepath.Dir(*file), 0700); err != nil {
			return err
		}
		if *invitation != "" {
			if _, err := os.Stat(*device); !os.IsNotExist(err) {
				return errors.New("device file already exists; reuse it without -invitation")
			}
			data, err := os.ReadFile(*invitation)
			if err != nil {
				return err
			}
			d, err := lifedrive.Enroll(*identity, data, "WeChat backup", func(d *lifedrive.Device) error { return d.Save(*device) }, func(code string) { fmt.Println("Approve WeChat backup on the phone. Verification code:", code) })
			if err != nil {
				return err
			}
			if err = d.Save(*device); err != nil {
				return err
			}
		}
		enrolled, err := lifedrive.LoadDevice(*device)
		if err != nil {
			return err
		}
		if *node != "" && enrolled.NodeID != *node {
			return errors.New("receiver enrollment belongs to a different node")
		}
		if _, err := os.Stat(*tokenFile); os.IsNotExist(err) {
			var random [32]byte
			if _, err = rand.Read(random[:]); err != nil {
				return err
			}
			file, err := os.OpenFile(*tokenFile, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
			if err != nil {
				return err
			}
			_, err = file.WriteString(base64.RawURLEncoding.EncodeToString(random[:]) + "\n")
			closeErr := file.Close()
			if err != nil {
				return err
			}
			if closeErr != nil {
				return closeErr
			}
		} else if err != nil {
			return err
		}
		cfg := config{Addr: "127.0.0.1:8787", Device: *device, TokenFile: *tokenFile, Tmp: filepath.Join(filepath.Dir(*file), "wechat-incoming")}
		data, _ := json.MarshalIndent(cfg, "", "  ")
		staged := *file + ".new"
		if err := os.WriteFile(staged, data, 0600); err != nil {
			return err
		}
		if err := os.Rename(staged, *file); err != nil {
			return err
		}
		fmt.Println("WeChat receiver configured. LifeDrive will start it automatically. Keep the token file private.")
		return nil
	}
	data, err := os.ReadFile(*file)
	if err != nil {
		return err
	}
	var cfg config
	if err = json.Unmarshal(data, &cfg); err != nil {
		return errors.New("invalid receiver configuration")
	}
	host, _, err := net.SplitHostPort(cfg.Addr)
	if err != nil || net.ParseIP(host) == nil || !net.ParseIP(host).IsLoopback() {
		return errors.New("receiver address must be loopback")
	}
	if !filepath.IsAbs(cfg.Device) || !filepath.IsAbs(cfg.TokenFile) || !filepath.IsAbs(cfg.Tmp) {
		return errors.New("receiver paths must be absolute")
	}
	d, err := lifedrive.LoadDevice(cfg.Device)
	if err != nil {
		return err
	}
	if *node != "" && d.NodeID != *node {
		return errors.New("receiver enrollment belongs to a different node")
	}
	token, err := os.ReadFile(cfg.TokenFile)
	if err != nil {
		return err
	}
	secret := strings.TrimSpace(string(token))
	if secret == "" {
		return errors.New("empty connection token")
	}
	if err = os.MkdirAll(cfg.Tmp, 0700); err != nil {
		return err
	}
	client := lifedrive.NewClient(d)
	var gate sync.Mutex
	chat := func(u *transport.Unpacked) (transport.Result, error) {
		gate.Lock()
		defer gate.Unlock()
		dir := filepath.Join(u.Dir, transport.ChatRoot)
		manifest, err := chatarchive.ReadManifest(dir)
		if err != nil {
			return transport.Result{}, err
		}
		result, err := chatarchive.Upload(client, dir, manifest, strings.TrimSuffix(cfg.Device, ".json")+".uploaded.json")
		if err != nil {
			return transport.Result{}, err
		}
		if !manifest.Partial {
			if err = chatarchive.WriteStatus(client, manifest.App, chatarchive.Status{Computer: manifest.Computer, Account: manifest.Account, Conversations: manifest.Conversations, Messages: manifest.Messages}); err != nil {
				return transport.Result{}, fmt.Errorf("archive stored but backup status could not be saved: %w", err)
			}
		}
		return transport.Result{Conversations: manifest.Conversations, Messages: manifest.Messages, Uploaded: result.Uploaded, Unchanged: result.Unchanged}, nil
	}
	control := func() (bool, error) {
		gate.Lock()
		defer gate.Unlock()
		c, _, err := chatarchive.ReadControl(client, "WeChat")
		return c.Backup, err
	}
	planner := func(data []byte) ([]string, error) {
		gate.Lock()
		defer gate.Unlock()
		var manifest chatarchive.Manifest
		if err := json.Unmarshal(data, &manifest); err != nil {
			return nil, err
		}
		return chatarchive.Plan(client, &manifest, strings.TrimSuffix(cfg.Device, ".json")+".uploaded.json")
	}
	fetcher := func(app, account, file string) ([]byte, error) {
		gate.Lock()
		defer gate.Unlock()
		return chatarchive.ReadCiphertext(client, app, account, file)
	}
	deletions := func(app, account string) (any, error) {
		gate.Lock()
		defer gate.Unlock()
		return chatarchive.ReadDeletions(client, app, account)
	}
	server := &http.Server{Addr: cfg.Addr, Handler: transport.Handler(secret, cfg.Tmp, 10<<30, nil, chat, control, transport.Hooks{Plan: planner, Fetch: fetcher, Deletions: deletions}), ReadHeaderTimeout: 15 * time.Second, IdleTimeout: 120 * time.Second}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	if *parent {
		go func() { _, _ = io.Copy(io.Discard, os.Stdin); cancel() }()
	}
	go func() {
		<-ctx.Done()
		end, done := context.WithTimeout(context.Background(), 10*time.Second)
		defer done()
		_ = server.Shutdown(end)
	}()
	err = server.ListenAndServe()
	if errors.Is(err, http.ErrServerClosed) {
		return nil
	}
	return err
}
