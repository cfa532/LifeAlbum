package lapp

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"strings"
	"time"
)

// A bounded local mailbox avoids network packages unavailable in ixgo. The
// service, not the interpreter, opens network connections and verifies proofs.
func householdRelay(values map[string]any) (map[string]any, error) {
	root, err := leitherRootDirectory()
	if err != nil {
		return nil, err
	}
	dir := joinUnixPath(root, ".lifedrive-household/relay")
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, fmt.Errorf("household service is not running")
	}
	if len(entries) >= 128 {
		return nil, fmt.Errorf("household service busy")
	}
	data, err := json.Marshal(values)
	if err != nil {
		return nil, err
	}
	file, err := os.CreateTemp(dir, "request-*.tmp")
	if err != nil {
		return nil, err
	}
	temporary := file.Name()
	defer os.Remove(temporary)
	name := strings.TrimSuffix(temporary, ".tmp")
	defer os.Remove(name + ".request")
	defer os.Remove(name + ".reply")
	_, err = file.Write(data)
	closeErr := file.Close()
	if err != nil {
		return nil, err
	}
	if closeErr != nil {
		return nil, closeErr
	}
	if err = os.Rename(temporary, name+".request"); err != nil {
		return nil, err
	}
	deadline := time.Now().Add(60 * time.Second)
	for time.Now().Before(deadline) {
		response, err := os.Open(name + ".reply")
		if err == nil {
			raw, readErr := io.ReadAll(io.LimitReader(response, 12*1024*1024+1))
			response.Close()
			if readErr != nil || len(raw) > 12*1024*1024 {
				return nil, fmt.Errorf("invalid household response")
			}
			var result map[string]any
			if json.Unmarshal(raw, &result) != nil {
				return nil, fmt.Errorf("invalid household response")
			}
			return result, nil
		}
		if !os.IsNotExist(err) {
			return nil, err
		}
		time.Sleep(20 * time.Millisecond)
	}
	return nil, fmt.Errorf("household service timed out")
}
func entryHouseholdRequest(c *ctx) (any, error) {
	packet := c.str("packet")
	if len(packet) == 0 || len(packet) > 9*1024*1024 {
		return nil, fmt.Errorf("invalid household request size")
	}
	return householdRelay(map[string]any{"kind": "sealed", "packet": packet})
}
func entryHouseholdFile(c *ctx) (any, error) {
	token := c.str("ticket")
	if len(token) != 43 || c.wr == nil {
		return nil, fmt.Errorf("invalid file request")
	}
	for offset := int64(0); ; {
		result, err := householdRelay(map[string]any{"kind": "file", "ticket": token, "offset": offset})
		if err != nil {
			return nil, err
		}
		if result["success"] != true {
			return nil, fmt.Errorf("file access refused or expired")
		}
		encoded, _ := result["bytes"].(string)
		data, err := base64.StdEncoding.DecodeString(encoded)
		if err != nil {
			return nil, err
		}
		if len(data) > 524288 {
			return nil, fmt.Errorf("invalid file chunk")
		}
		if len(data) > 0 {
			if _, err = c.wr.Write(data); err != nil {
				return nil, err
			}
			offset += int64(len(data))
		}
		if result["eof"] == true {
			return nil, nil
		}
		if len(data) == 0 {
			return nil, fmt.Errorf("incomplete file")
		}
	}
}
