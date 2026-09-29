package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	goruntime "runtime"
	"strings"
)

// Runs on the Leither host, using its configuration only to find the local RPC
// port. No node-specific configuration enters the application or release.
func configureNode(root string) error {
	root, err := filepath.Abs(root)
	if err != nil {
		return err
	}
	port := 4800
	for _, name := range []string{"SystemVars.json", "systemvars.json"} {
		raw, e := os.ReadFile(filepath.Join(root, name))
		if os.IsNotExist(e) {
			continue
		}
		if e != nil {
			return e
		}
		var vars map[string]any
		if json.Unmarshal(raw, &vars) != nil {
			return errors.New("invalid Leither system variables")
		}
		if value := number(vars["ServicePort"]); value > 0 && value <= 65535 {
			port = int(value)
		}
		break
	}
	dir := filepath.Join(root, ".lifedrive-household")
	if err = os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	path := filepath.Join(dir, "identity.json")
	if _, err = os.Stat(path); err == nil {
		fmt.Println(path)
		return nil
	} else if !os.IsNotExist(err) {
		return err
	}
	leitherName := "Leither"
	if goruntime.GOOS == "windows" {
		leitherName = "Leither.exe"
	}
	cfg := config{Transport: "leither", Listen: "127.0.0.1:4811", PublicURL: "http://drive.lepan.org", StateDir: filepath.Join(dir, "state"), LeitherRoot: root, LeitherBinary: filepath.Join(root, leitherName), Upstream: fmt.Sprintf("http://127.0.0.1:%d", port), AppID: "FKI2uZtAp6ZjUeecxQ4PvBq4bvK"}
	if saved, e := os.ReadFile(filepath.Join(root, "lifeDrive.appid")); e == nil && strings.TrimSpace(string(saved)) != cfg.AppID {
		return errors.New("existing application MID differs; household setup stopped")
	}
	value, err := newRuntime(cfg).rpc.GetVar("", "hostid")
	if err != nil {
		return err
	}
	cfg.NodeID = fmt.Sprint(value)
	if len(cfg.NodeID) != 27 {
		return errors.New("could not identify the running Leither node")
	}
	if err = atomicJSON(path, cfg); err != nil {
		return err
	}
	fmt.Println(path)
	return nil
}
