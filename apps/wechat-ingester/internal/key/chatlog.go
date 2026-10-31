package key

import (
	"fmt"
	"os/exec"
)

// Chatlog acquires the account key via the local `chatlog` helper, which reads
// it from the running WeChat process on this machine. This is the one
// OS-specific, process-local step; it is deliberately delegated to the vetted
// external tool rather than reimplemented here.
//
// This is a thin wrapper to be completed once chatlog's key subcommand and
// output format are pinned on the target machine (the invocation differs
// slightly between macOS and Windows). It returns a clear error until then so
// the rest of the pipeline is testable without it.
type Chatlog struct {
	// Bin is the chatlog executable (looked up on PATH if empty).
	Bin string
}

// Key runs chatlog to extract the key for account. WeChat must be running and
// logged into that account.
func (c Chatlog) Key(account string) ([]byte, error) {
	bin := c.Bin
	if bin == "" {
		bin = "chatlog"
	}
	if _, err := exec.LookPath(bin); err != nil {
		return nil, fmt.Errorf("key: chatlog not found on PATH; install it to acquire the account key locally: %w", err)
	}
	// TODO(first-run): pin the exact chatlog key subcommand and parse its
	// output. Kept unwired on purpose until verified against the installed
	// chatlog version so we don't ship a guessed invocation.
	return nil, fmt.Errorf("key: chatlog invocation not yet wired; run the chatlog key step manually and cache the key, or complete Chatlog.Key for the installed version")
}
