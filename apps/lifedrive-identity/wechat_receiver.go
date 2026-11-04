package main

import (
	"bytes"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	goruntime "runtime"
	"strconv"
	"time"
)

// The standard installer supplies the encrypted-only receiver beside this
// executable. Configuration is private, per node, and absent until account
// enrollment has been explicitly completed. No additional service installation
// or new authority key is required for WeChat.
func manageWeChatReceiver(cfg config) func() {
	stop := make(chan struct{})
	go func() {
		ticker := time.NewTicker(5 * time.Second)
		defer ticker.Stop()
		var command *exec.Cmd
		var pipe *os.File
		var exited chan error
		var previous []byte
		shutdown := func() {
			if command == nil {
				return
			}
			if pipe != nil {
				_ = pipe.Close()
			}
			select {
			case <-exited:
			case <-time.After(15 * time.Second):
				_ = command.Process.Kill()
				<-exited
			}
			command = nil
			pipe = nil
			exited = nil
		}
		defer shutdown()
		for {
			executable, err := os.Executable()
			if err != nil {
				return
			}
			name := "lifedrive-wechat-receiver-" + goruntime.GOOS + "-" + goruntime.GOARCH
			if goruntime.GOOS == "windows" {
				name += ".exe"
			}
			binary := filepath.Join(filepath.Dir(executable), name)
			configPath := filepath.Join(cfg.StateDir, "wechat-receiver.json")
			data, err := os.ReadFile(configPath)
			// Re-running configuration also restarts the receiver when the token
			// file changed but configuration paths stayed the same.
			if err == nil {
				if info, e := os.Stat(configPath); e == nil {
					data = append(data, []byte(strconv.FormatInt(info.ModTime().UnixNano(), 10))...)
				}
			}
			if err != nil {
				shutdown()
				previous = nil
			} else if _, err = os.Stat(binary); err == nil {
				if command != nil {
					select {
					case <-exited:
						command = nil
						exited = nil
						if pipe != nil {
							_ = pipe.Close()
							pipe = nil
						}
					default:
					}
				}
				if command != nil && !bytes.Equal(previous, data) {
					shutdown()
				}
				if command == nil {
					read, write, e := os.Pipe()
					if e == nil {
						child := exec.Command(binary, "-config", configPath, "-node", cfg.NodeID, "-parent-stdin")
						child.Stdin = read
						child.Stdout = os.Stdout
						child.Stderr = os.Stderr
						if e = child.Start(); e == nil {
							_ = read.Close()
							command = child
							pipe = write
							previous = append([]byte(nil), data...)
							exited = make(chan error, 1)
							done := exited
							go func() { done <- child.Wait() }()
							log.Print("WeChat encrypted archive receiver started")
						} else {
							_ = read.Close()
							_ = write.Close()
							log.Print("WeChat receiver could not start; ordinary LifeDrive service continues")
						}
					}
				}
			}
			select {
			case <-stop:
				return
			case <-ticker.C:
			}
		}
	}()
	return func() { close(stop) }
}
