package transport

import (
	"crypto/subtle"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"time"
)

// Result is the JSON the node returns after ingesting a bundle.
type Result struct {
	OK            bool `json:"ok"`
	Conversations int  `json:"conversations"`
	Messages      int  `json:"messages"`
	MediaStored   int  `json:"media_stored"`
	MediaWxgf     int  `json:"media_wxgf"`
	// Encrypted chat archive (/chat-ingest): files written to the backup area
	// and files skipped because they had not changed.
	Uploaded  int    `json:"uploaded,omitempty"`
	Unchanged int    `json:"unchanged,omitempty"`
	Error     string `json:"error,omitempty"`
}

// Push streams bundlePath to the node's ingest endpoint with a Bearer token and
// returns the node's Result. The HTTP client has no total timeout because a
// large media tree can take a while to upload and ingest; it relies on TCP
// keepalive and the server's own read timeout.
func Push(endpoint, token, bundlePath string) (*Result, error) {
	f, err := os.Open(bundlePath)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		return nil, err
	}
	req, err := http.NewRequest(http.MethodPost, endpoint, f)
	if err != nil {
		return nil, err
	}
	req.ContentLength = st.Size()
	req.Header.Set("Content-Type", "application/gzip")
	req.Header.Set("Authorization", "Bearer "+token)

	resp, err := (&http.Client{}).Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("ingest endpoint returned %s: %s", resp.Status, strings.TrimSpace(string(body)))
	}
	var r Result
	if err := json.Unmarshal(body, &r); err != nil {
		return nil, fmt.Errorf("ingest endpoint returned non-JSON: %s", strings.TrimSpace(string(body)))
	}
	return &r, nil
}

// Ingestor runs the extractor over an unpacked bundle and returns a Result. It
// is supplied by the node binary so this package stays decoupled from the
// extractor and its toolchain.
type Ingestor func(u *Unpacked) (Result, error)

// Serve runs the node-side ingest HTTP server. TLS is expected to be terminated
// by Cloudflare (or another reverse proxy) in front, so this listens on plain
// HTTP bound to localhost and the tunnel connects to it. token guards /ingest
// with a constant-time Bearer check. tmpRoot is where bundles are unpacked
// (""=OS temp). maxBytes caps bundle size. chat, when set, serves
// /chat-ingest for encrypted chat archives the same way.
func Serve(addr, token, tmpRoot string, maxBytes int64, ingest, chat Ingestor) error {
	mux := http.NewServeMux()
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		io.WriteString(w, `{"ok":true}`)
	})
	mux.HandleFunc("/ingest", bundleHandler(token, tmpRoot, maxBytes, ingest))
	if chat != nil {
		mux.HandleFunc("/chat-ingest", bundleHandler(token, tmpRoot, maxBytes, chat))
	}
	srv := &http.Server{
		Addr:        addr,
		Handler:     mux,
		ReadTimeout: 0, // large uploads; MaxBytesReader bounds size instead
		IdleTimeout: 120 * time.Second,
	}
	return srv.ListenAndServe()
}

// bundleHandler authenticates, unpacks one bundle and runs ingest on it.
func bundleHandler(token, tmpRoot string, maxBytes int64, ingest Ingestor) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			httpErr(w, http.StatusMethodNotAllowed, "POST only")
			return
		}
		if !authOK(r, token) {
			httpErr(w, http.StatusUnauthorized, "bad token")
			return
		}
		body := r.Body
		if maxBytes > 0 {
			body = http.MaxBytesReader(w, r.Body, maxBytes)
		}
		u, err := Unpack(body, tmpRoot, maxBytes)
		if err != nil {
			httpErr(w, http.StatusBadRequest, err.Error())
			return
		}
		defer os.RemoveAll(u.Dir)
		res, err := ingest(u)
		if err != nil {
			res.OK = false
			res.Error = err.Error()
			writeJSON(w, http.StatusInternalServerError, res)
			return
		}
		res.OK = true
		writeJSON(w, http.StatusOK, res)
	}
}

func authOK(r *http.Request, token string) bool {
	got := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
	if token == "" || got == "" {
		return false
	}
	return subtle.ConstantTimeCompare([]byte(got), []byte(token)) == 1
}

func httpErr(w http.ResponseWriter, code int, msg string) {
	writeJSON(w, code, Result{OK: false, Error: msg})
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}
