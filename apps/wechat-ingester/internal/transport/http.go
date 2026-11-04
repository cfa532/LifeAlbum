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

// GetControl asks the node whether the phone's switch is on. The endpoint is
// the chat-ingest URL; its companion /chat-control is derived from it. A node
// too old to answer (404) is treated as on, so an unchanged node keeps backing
// up as before.
func GetControl(chatEndpoint, token string) (Control, error) {
	u := strings.TrimSuffix(chatEndpoint, "/chat-ingest") + "/chat-control"
	req, err := http.NewRequest(http.MethodGet, u, nil)
	if err != nil {
		return Control{}, err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	resp, err := (&http.Client{Timeout: time.Minute}).Do(req)
	if err != nil {
		return Control{}, err
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if resp.StatusCode == http.StatusNotFound {
		return Control{OK: true, Backup: true}, nil
	}
	if resp.StatusCode != http.StatusOK {
		return Control{}, fmt.Errorf("chat-control returned %s: %s", resp.Status, strings.TrimSpace(string(body)))
	}
	var c struct {
		OK     bool  `json:"ok"`
		Backup *bool `json:"backup"`
	}
	if err := json.Unmarshal(body, &c); err != nil {
		return Control{}, fmt.Errorf("chat-control returned non-JSON: %s", strings.TrimSpace(string(body)))
	}
	if !c.OK || c.Backup == nil {
		return Control{}, fmt.Errorf("chat-control returned an invalid control record")
	}
	return Control{OK: true, Backup: *c.Backup}, nil
}

// Ingestor runs the extractor over an unpacked bundle and returns a Result. It
// is supplied by the node binary so this package stays decoupled from the
// extractor and its toolchain.
type Ingestor func(u *Unpacked) (Result, error)

// Control is the on/off intent the node reports to the computer's chat-push
// agent so it runs only while the phone's switch is on.
type Control struct {
	OK     bool `json:"ok"`
	Backup bool `json:"backup"`
}

// Serve runs the node-side ingest HTTP server. TLS is expected to be terminated
// by Cloudflare (or another reverse proxy) in front, so this listens on plain
// HTTP bound to localhost and the tunnel connects to it. token guards /ingest
// with a constant-time Bearer check. tmpRoot is where bundles are unpacked
// (""=OS temp). maxBytes caps bundle size. chat, when set, serves
// /chat-ingest for encrypted chat archives the same way. control, when set,
// answers GET /chat-ingest's companion /chat-control with the on/off intent.
// Handler can also serve encrypted archives without the legacy raw-database endpoint.
func Handler(token, tmpRoot string, maxBytes int64, ingest, chat Ingestor, control func() (bool, error)) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		io.WriteString(w, `{"ok":true}`)
	})
	if ingest != nil {
		mux.HandleFunc("/ingest", bundleHandler(token, tmpRoot, maxBytes, ingest))
	}
	if chat != nil {
		mux.HandleFunc("/chat-ingest", bundleHandler(token, tmpRoot, maxBytes, chat))
	}
	if control != nil {
		mux.HandleFunc("/chat-control", func(w http.ResponseWriter, r *http.Request) {
			if r.Method != http.MethodGet {
				w.Header().Set("Allow", "GET")
				httpErr(w, http.StatusMethodNotAllowed, "GET only")
				return
			}
			if !authOK(r, token) {
				httpErr(w, http.StatusUnauthorized, "bad token")
				return
			}
			on, err := control()
			if err != nil {
				httpErr(w, http.StatusInternalServerError, err.Error())
				return
			}
			writeJSON(w, http.StatusOK, Control{OK: true, Backup: on})
		})
	}
	return mux
}

func Serve(addr, token, tmpRoot string, maxBytes int64, ingest, chat Ingestor, control func() (bool, error)) error {
	srv := &http.Server{Addr: addr, Handler: Handler(token, tmpRoot, maxBytes, ingest, chat, control), IdleTimeout: 120 * time.Second, ReadHeaderTimeout: 15 * time.Second}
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
