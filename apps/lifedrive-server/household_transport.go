package lapp

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"
)

// This is a fixed local service, never a client-selected proxy destination.
// Leither continues to own the public address and DHT discovery. The service
// verifies the device signature and nonce before performing any operation.
func entryHouseholdRequest(c *ctx) (any, error) {
	body := c.str("packet")
	if len(body) == 0 || len(body) > 9*1024*1024 {
		return nil, fmt.Errorf("invalid household request size")
	}
	req, err := http.NewRequest("POST", "http://127.0.0.1:4811/v1/sealed", strings.NewReader(body))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")

	client := &http.Client{Timeout: 60 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return fmt.Errorf("redirect refused") }}
	response, err := client.Do(req)
	if err != nil {
		return nil, fmt.Errorf("household service is not running")
	}
	defer response.Body.Close()
	data, err := io.ReadAll(io.LimitReader(response.Body, 12*1024*1024+1))
	if err != nil || len(data) > 12*1024*1024 {
		return nil, fmt.Errorf("invalid household response")
	}
	var result map[string]any
	if json.Unmarshal(data, &result) != nil {
		return nil, fmt.Errorf("invalid household response")
	}
	return result, nil
}

func entryHouseholdFile(c *ctx) (any, error) {
	token := c.str("ticket")
	if len(token) != 43 {
		return nil, fmt.Errorf("invalid file ticket")
	}
	req, err := http.NewRequest("GET", "http://127.0.0.1:4811/v1/file?ticket="+url.QueryEscape(token), nil)
	if err != nil {
		return nil, err
	}
	client := &http.Client{Timeout: 5 * time.Minute, CheckRedirect: func(*http.Request, []*http.Request) error { return fmt.Errorf("redirect refused") }}
	response, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	if response.StatusCode != 200 {
		return nil, fmt.Errorf("file ticket expired or revoked")
	}
	if c.wr == nil {
		return nil, fmt.Errorf("file streaming requires HTTP entry")
	}
	_, err = io.Copy(c.wr, response.Body)
	return nil, err
}
