package main

import (
	"io"
	"net/http"
	"strings"
	"time"
)

// Serve only the built application, never a generic /mm reverse proxy. This
// route cannot name a private MiMei or traverse the configured web directory.
func (s *service) web(w http.ResponseWriter, r *http.Request) {
	if r.Method != "GET" && r.Method != "HEAD" {
		w.WriteHeader(405)
		return
	}
	name := ""
	switch r.URL.Path {
	case "/":
		if r.URL.Query().Get("household") != "1" {
			http.Redirect(w, r, "/?household=1", http.StatusTemporaryRedirect)
			return
		}
		name = "index.html"
	case "/lifedrive.js":
		name = "lifedrive.js"
	case "/mm/" + s.cfg.AppID + ":last/lifedrive.js":
		name = "lifedrive.js"
	default:
		http.NotFound(w, r)
		return
	}
	// Fetch only these two public app objects from the configured loopback
	// Leither. Following app:last keeps web updates on the stable application
	// MID; a stale installer copy is never substituted for an unavailable app.
	client := &http.Client{Timeout: 15 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	request, err := http.NewRequestWithContext(r.Context(), "GET", strings.TrimRight(s.cfg.Upstream, "/")+"/mm/"+s.cfg.AppID+":last/"+name, nil)
	if err != nil {
		http.Error(w, "Application unavailable", 503)
		return
	}
	response, err := client.Do(request)
	if err != nil {
		http.Error(w, "Application unavailable", 503)
		return
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		http.Error(w, "Application unavailable", 503)
		return
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, 4*1024*1024+1))
	if err != nil || len(data) > 4*1024*1024 {
		http.Error(w, "Application unavailable", 503)
		return
	}
	if name == "index.html" {
		// The Leither bootstrap is retained for legacy nodes. Household mode loads
		// its public bundle from this authenticated origin instead of raw /mm.
		source := string(data)
		start := strings.Index(source, "<script>")
		if start >= 0 {
			end := strings.Index(source[start:], "</script>")
			if end >= 0 {
				source = source[:start] + `<script type="module" src="/lifedrive.js"></script>` + source[start+end+9:]
			}
		}
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		_, _ = w.Write([]byte(source))
		return
	}
	w.Header().Set("Content-Type", "text/javascript; charset=utf-8")
	_, _ = w.Write(data)
}
