package main

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"time"
)

// Direct discovery leaves Leither's own endpoints reachable. Enrollment must
// therefore verify the raw MiMei route too, not just the broker's RPC policy.
// Indeterminate responses stop activation rather than accepting a configuration
// flag as evidence that private identity records are protected.
func (rt *runtime) verifyPrivateHTTP(mid string) error {
	if rt.cfg.Transport != "leither" {
		return nil
	}
	client := &http.Client{Timeout: 10 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	for _, suffix := range []string{"", "/"} {
		response, err := client.Get(strings.TrimRight(rt.cfg.Upstream, "/") + "/mm/" + mid + ":last" + suffix)
		if err != nil {
			return errors.New("could not verify native private MiMei access")
		}
		data, readErr := io.ReadAll(io.LimitReader(response.Body, 65537))
		response.Body.Close()
		if readErr != nil {
			return errors.New("could not verify native private MiMei access")
		}
		if response.StatusCode == 401 || response.StatusCode == 403 || response.StatusCode == 404 {
			continue
		}
		var failure map[string]any
		if response.StatusCode == 200 && json.Unmarshal(data, &failure) == nil && failure["success"] == false {
			continue
		}
		return errors.New("Leither raw MiMei route did not deny anonymous access; household activation stopped")
	}
	return nil
}
