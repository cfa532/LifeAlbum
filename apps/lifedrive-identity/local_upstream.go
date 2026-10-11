package main

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/hprose/hprose-golang/v3/rpc/core"
	rpchttp "github.com/hprose/hprose-golang/v3/rpc/http"
)

// Only a request-building origin: localUpstream replaces it before any dial.
const localLeitherOrigin = "http://leither.invalid"

var registerLocalHTTP sync.Once

// Read on every request, including while the service remains running. Never
// treat a malformed or temporarily incomplete file as permission to use an old
// port. The saved upstream is only a fallback for installations without either
// spelling of Leither's configuration file.
func leitherServicePort(root string) (int, bool, error) {
	if root == "" {
		return 0, false, nil
	}
	for _, name := range []string{"SystemVars.json", "systemvars.json"} {
		raw, err := os.ReadFile(filepath.Join(root, name))
		if os.IsNotExist(err) {
			continue
		}
		if err != nil {
			return 0, true, errors.New("could not read Leither service port")
		}
		var vars struct{ ServicePort json.RawMessage }
		if json.Unmarshal(raw, &vars) != nil {
			return 0, true, errors.New("invalid Leither system variables")
		}
		value := string(vars.ServicePort)
		if len(value) > 0 && value[0] == '"' {
			if json.Unmarshal(vars.ServicePort, &value) != nil {
				return 0, true, errors.New("invalid Leither service port")
			}
		}
		port, err := strconv.Atoi(value)
		if err != nil || port < 1 || port > 65535 {
			return 0, true, errors.New("invalid Leither service port")
		}
		return port, true, nil
	}
	return 0, false, nil
}

type localUpstream struct {
	cfg        config
	transport  *http.Transport
	mu         sync.Mutex
	checked    string
	checkErr   error
	checkUntil time.Time
}

func (rt *runtime) localTransport() *localUpstream {
	rt.upstreamOnce.Do(func() {
		registerLocalHTTP.Do(rpchttp.RegisterTransport)
		transport := http.DefaultTransport.(*http.Transport).Clone()
		transport.Proxy = nil // Loopback credentials must never use a proxy.
		transport.DialContext = (&net.Dialer{Timeout: time.Second, KeepAlive: 30 * time.Second}).DialContext
		transport.MaxIdleConnsPerHost = 100
		transport.IdleConnTimeout = time.Minute
		rt.upstream = &localUpstream{cfg: rt.cfg, transport: transport}
	})
	return rt.upstream
}

func (rt *runtime) localHTTPClient(timeout time.Duration) *http.Client {
	return &http.Client{Transport: rt.localTransport(), Timeout: timeout,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
}

func (rt *runtime) localRPCClient(timeout time.Duration) *core.Client {
	httpClient := rt.localHTTPClient(timeout)
	client := core.NewClient(localLeitherOrigin + "/webapi/")
	client.Timeout = timeout
	client.GetTransport("http").(*rpchttp.Transport).HTTPClient = *httpClient
	// All RPC clients share the resolver, but keep their individual deadlines.
	return client
}

func (t *localUpstream) endpoint(ctx context.Context) (*url.URL, error) {
	port, found, err := leitherServicePort(t.cfg.LeitherRoot)
	if err != nil {
		return nil, err
	}
	origin := t.cfg.Upstream
	if found {
		origin = "http://127.0.0.1:" + strconv.Itoa(port)
	}
	u, err := url.Parse(origin)
	if err != nil || u.Scheme != "http" || (u.Hostname() != "127.0.0.1" && u.Hostname() != "::1") || u.User != nil || u.RawQuery != "" || u.Fragment != "" {
		return nil, errors.New("could not discover a local Leither endpoint")
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if t.checked == origin && time.Now().Before(t.checkUntil) {
		return u, t.checkErr
	}
	// Do not inherit the caller's Hprose ClientContext into this independent
	// anonymous probe. Propagate only cancellation and a bounded deadline.
	probeCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	stop := context.AfterFunc(ctx, cancel)
	defer cancel()
	defer stop()
	if t.cfg.NodeID != "" {
		probe := core.NewClient(strings.TrimRight(origin, "/") + "/webapi/")
		probe.Timeout = 5 * time.Second
		probe.GetTransport("http").(*rpchttp.Transport).HTTPClient = http.Client{
			Transport:     t.transport,
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		}
		result, probeErr := probe.InvokeContext(probeCtx, "GetVar", []any{"", "hostid"})
		if probeErr != nil {
			err = errors.New("local Leither node is unavailable")
		} else if len(result) != 1 || result[0] != t.cfg.NodeID {
			err = errors.New("local Leither node identity mismatch")
		}
	}
	if ctx.Err() != nil {
		return nil, ctx.Err()
	}
	t.checked, t.checkErr = origin, err
	t.checkUntil = time.Now().Add(30 * time.Second)
	if err != nil {
		// Coalesce failures without queuing a new five-second probe per caller.
		t.checkUntil = time.Now().Add(time.Second)
	}
	return u, err
}

func (t *localUpstream) RoundTrip(request *http.Request) (*http.Response, error) {
	endpoint, err := t.endpoint(request.Context())
	if err != nil {
		if request.Body != nil {
			request.Body.Close()
		}
		return nil, err
	}
	forward := request.Clone(request.Context())
	forward.URL.Scheme, forward.URL.Host = endpoint.Scheme, endpoint.Host
	forward.URL.Path = strings.TrimRight(endpoint.Path, "/") + request.URL.Path
	forward.URL.RawPath = ""
	forward.Host = endpoint.Host
	response, err := t.transport.RoundTrip(forward)
	if err != nil && request.Context().Err() == nil {
		t.mu.Lock()
		if t.checked == endpoint.String() {
			t.checkUntil = time.Time{}
		}
		t.mu.Unlock()
	}
	// Never replay an RPC here: an interrupted mutation may have committed.
	// The next call resolves the port again and verifies the replacement node.
	return response, err
}
