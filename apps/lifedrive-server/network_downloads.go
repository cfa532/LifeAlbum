package lapp

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
)

// A normal HTTP response, not a JSON RPC response: the browser's download
// manager saves each chunk as it arrives. No file or ZIP is buffered in JS.
func entryNetworkShareDownload(c *ctx) (any, error) {
	if failure := versionFailure(c); failure != nil {
		return failure, nil
	}
	if !householdActive() || len(c.str("ticket")) != 43 {
		return nil, fmt.Errorf("download unavailable")
	}
	response, ok := c.wr.(http.ResponseWriter)
	if !ok {
		return nil, fmt.Errorf("streaming download requires an HTTP response writer")
	}
	rpc := householdClient()
	defer rpc.HouseholdClose()
	call := func(op string, offset int64) (map[string]any, error) {
		packet, _ := json.Marshal(map[string]any{"ticket": c.str("ticket"), "op": op, "offset": offset})
		raw, err := rpc.HouseholdNetworkDownload(string(packet))
		value, err := householdResponse(raw, err)
		if err != nil {
			return nil, err
		}
		if value["download_error"] != nil {
			return nil, fmt.Errorf("download interrupted or expired")
		}
		return value, nil
	}
	head, err := call("head", 0)
	if err != nil {
		return nil, err
	}
	defer call("close", 0)
	header := response.Header()
	header.Set("Content-Type", fmt.Sprint(head["content_type"]))
	header.Set("Content-Disposition", fmt.Sprint(head["disposition"]))
	header.Set("X-Content-Type-Options", "nosniff")
	header.Set("Cache-Control", "no-store")
	header.Set("Referrer-Policy", "no-referrer")
	header.Set("X-Accel-Buffering", "no")
	if head["folder"] == false {
		header.Set("Content-Length", fmt.Sprint(head["size"]))
	}
	for offset := int64(0); ; {
		part, err := call("read", offset)
		// Do not turn a failed archive into a successfully completed HTTP body.
		if err != nil {
			panic(http.ErrAbortHandler)
		}
		encoded, _ := part["bytes"].(string)
		data, err := base64.StdEncoding.DecodeString(encoded)
		if err != nil || len(data) > 524288 {
			panic(http.ErrAbortHandler)
		}
		if _, err = response.Write(data); err != nil {
			return nil, err
		}
		if flush, ok := response.(http.Flusher); ok {
			flush.Flush()
		}
		offset += int64(len(data))
		if part["eof"] == true {
			return nil, nil
		}
		if len(data) == 0 {
			panic(http.ErrAbortHandler)
		}
	}
}
