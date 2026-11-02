package db

import (
	"encoding/json"
	"fmt"
	"os/exec"
)

// sqlite3Bin is the SQLite CLI used to read decrypted databases. It ships with
// macOS and is present on most systems; this avoids a cgo/driver dependency
// (the Go module proxy is not reachable in some build environments).
var sqlite3Bin = "sqlite3"

// Query runs a read-only query against a plaintext SQLite file and returns the
// rows as maps (exported wrapper over queryJSON).
func Query(dbPath, sql string) ([]map[string]any, error) { return queryJSON(dbPath, sql) }

// queryJSON runs a read-only query against a plaintext SQLite file and returns
// the rows as maps. It uses the CLI's -json output.
func queryJSON(dbPath, sql string) ([]map[string]any, error) {
	cmd := exec.Command(sqlite3Bin, "-readonly", "-json", dbPath, sql)
	out, err := cmd.Output()
	if err != nil {
		if ee, ok := err.(*exec.ExitError); ok {
			return nil, fmt.Errorf("sqlite3: %v: %s", err, ee.Stderr)
		}
		return nil, fmt.Errorf("sqlite3 (is the CLI installed?): %w", err)
	}
	out = trimSpace(out)
	if len(out) == 0 {
		return nil, nil
	}
	var rows []map[string]any
	if err := json.Unmarshal(out, &rows); err != nil {
		return nil, fmt.Errorf("sqlite3: parsing json: %w", err)
	}
	return rows, nil
}

func trimSpace(b []byte) []byte {
	i, j := 0, len(b)
	for i < j && (b[i] == ' ' || b[i] == '\n' || b[i] == '\t' || b[i] == '\r') {
		i++
	}
	for j > i && (b[j-1] == ' ' || b[j-1] == '\n' || b[j-1] == '\t' || b[j-1] == '\r') {
		j--
	}
	return b[i:j]
}
