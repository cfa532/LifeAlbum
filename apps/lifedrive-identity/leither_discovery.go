package main

import (
	"bufio"
	"bytes"
	"errors"
	"fmt"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	goruntime "runtime"
	"strconv"
	"strings"
)

// The service used to trust leither_root and leither_binary as written by
// -configure-node. Those are paths, and a node's paths change underneath it:
// a data disk is remounted elsewhere, a symlinked root is repointed, a system
// disk is replaced. The service then kept running commands in, and reading
// files from, a directory the node no longer uses. It now finds the Leither
// that is actually running for its node at startup. The node ID is the
// identity; paths are only where that node happens to live today.

type leitherProcess struct{ root, binary string }

var errLeitherDiscoveryUnsupported = errors.New("Leither process discovery is not supported on this platform")

// discoverLeither replaces cfg.LeitherRoot and cfg.LeitherBinary with those of
// the running Leither whose hostid is cfg.NodeID. Every Leither process is a
// candidate (the server and any CLI it has spawned share a root); a candidate
// counts only when its own service port answers with this node's ID, so a
// second node on the same host, or a CLI run in another directory, is never
// chosen. Where processes cannot be listed, the configured paths are kept.
func discoverLeither(cfg *config) error {
	processes, err := runningLeither()
	if errors.Is(err, errLeitherDiscoveryUnsupported) {
		return nil
	}
	if err != nil {
		return err
	}
	tried := map[string]bool{}
	for _, p := range processes {
		if tried[p.root] {
			continue
		}
		tried[p.root] = true
		if _, found, err := leitherServicePort(p.root); err != nil || !found {
			continue
		}
		candidate := *cfg
		candidate.LeitherRoot, candidate.LeitherBinary = p.root, p.binary
		value, err := newRuntime(candidate).rpc.GetVar("", "hostid")
		if err != nil || fmt.Sprint(value) != cfg.NodeID {
			continue
		}
		configured, _ := filepath.EvalSymlinks(cfg.LeitherRoot)
		if configured != p.root || cfg.LeitherBinary != p.binary {
			log.Printf("Leither for node %s is running in %s (%s); configured %s (%s)",
				cfg.NodeID, p.root, p.binary, cfg.LeitherRoot, cfg.LeitherBinary)
		}
		cfg.LeitherRoot, cfg.LeitherBinary = p.root, p.binary
		return nil
	}
	return fmt.Errorf("no running Leither serves node %s (%d Leither processes found); start Leither first", cfg.NodeID, len(processes))
}

func runningLeither() ([]leitherProcess, error) {
	switch goruntime.GOOS {
	case "linux":
		return linuxLeither()
	case "darwin":
		return darwinLeither()
	}
	return nil, errLeitherDiscoveryUnsupported
}

// linuxLeither reads /proc: the process name, and the working directory and
// executable with symlinks resolved. Processes of other users that cannot be
// inspected are skipped.
func linuxLeither() ([]leitherProcess, error) {
	entries, err := os.ReadDir("/proc")
	if err != nil {
		return nil, err
	}
	var found []leitherProcess
	for _, e := range entries {
		if _, err := strconv.Atoi(e.Name()); err != nil {
			continue
		}
		dir := filepath.Join("/proc", e.Name())
		comm, err := os.ReadFile(filepath.Join(dir, "comm"))
		if err != nil || strings.TrimSpace(string(comm)) != "Leither" {
			continue
		}
		root, err1 := filepath.EvalSymlinks(filepath.Join(dir, "cwd"))
		binary, err2 := filepath.EvalSymlinks(filepath.Join(dir, "exe"))
		if err1 != nil || err2 != nil {
			continue
		}
		found = append(found, leitherProcess{root: root, binary: binary})
	}
	return found, nil
}

// darwinLeither asks pgrep for the processes and lsof for each one's working
// directory (cwd) and executable (the first txt entry).
func darwinLeither() ([]leitherProcess, error) {
	out, err := exec.Command("pgrep", "-x", "Leither").Output()
	if err != nil {
		var exit *exec.ExitError
		if errors.As(err, &exit) && exit.ExitCode() == 1 {
			return nil, nil // none running
		}
		return nil, err
	}
	var found []leitherProcess
	for _, field := range strings.Fields(string(out)) {
		pid, err := strconv.Atoi(field)
		if err != nil {
			continue
		}
		root, err1 := lsofPath(pid, "cwd")
		binary, err2 := lsofPath(pid, "txt")
		if err1 != nil || err2 != nil {
			continue
		}
		root, err1 = filepath.EvalSymlinks(root)
		binary, err2 = filepath.EvalSymlinks(binary)
		if err1 != nil || err2 != nil {
			continue
		}
		found = append(found, leitherProcess{root: root, binary: binary})
	}
	return found, nil
}

func lsofPath(pid int, fd string) (string, error) {
	out, err := exec.Command("lsof", "-a", "-p", strconv.Itoa(pid), "-d", fd, "-Fn").Output()
	if err != nil {
		return "", err
	}
	scanner := bufio.NewScanner(bytes.NewReader(out))
	for scanner.Scan() {
		if line := scanner.Text(); strings.HasPrefix(line, "n/") {
			return line[1:], nil
		}
	}
	return "", fmt.Errorf("lsof reported no %s for process %d", fd, pid)
}
