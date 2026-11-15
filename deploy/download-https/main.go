package main

import (
	"crypto/tls"
	"errors"
	"flag"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"os/signal"
	"regexp"
	"sync/atomic"
	"syscall"
	"time"
)

var ticketPath = regexp.MustCompile(`^/lifedrive/download/[A-Za-z0-9_-]{43}$`)

func main() {
	listen := flag.String("listen", ":8443", "TLS listen address")
	relay := flag.String("relay", "127.0.0.1:8010", "local download relay")
	certFile := flag.String("cert", "", "PEM certificate chain")
	keyFile := flag.String("key", "", "PEM private key")
	flag.Parse()

	host, _, err := net.SplitHostPort(*relay)
	if err != nil || !net.ParseIP(host).IsLoopback() {
		log.Fatal("download relay must be on loopback")
	}

	var certificate atomic.Pointer[tls.Certificate]
	reload := func() error {
		pair, err := tls.LoadX509KeyPair(*certFile, *keyFile)
		if err == nil {
			certificate.Store(&pair)
		}
		return err
	}
	if err := reload(); err != nil {
		log.Fatalf("load TLS certificate: %v", err)
	}
	hup := make(chan os.Signal, 1)
	signal.Notify(hup, syscall.SIGHUP)
	go func() {
		for range hup {
			if err := reload(); err != nil {
				log.Printf("reload TLS certificate: %v", err)
			}
		}
	}()

	target := &url.URL{Scheme: "http", Host: *relay}
	proxy := &httputil.ReverseProxy{
		Rewrite: func(request *httputil.ProxyRequest) {
			request.SetURL(target)
			request.Out.Header.Del("Cookie")
			request.Out.Header.Del("Authorization")
		},
		// Relay failures can contain the ticket URL. Keep it out of service logs.
		ErrorLog: log.New(io.Discard, "", 0),
		ErrorHandler: func(w http.ResponseWriter, _ *http.Request, _ error) {
			http.Error(w, "download relay unavailable", http.StatusBadGateway)
		},
		ModifyResponse: func(response *http.Response) error {
			if response.StatusCode >= 300 && response.StatusCode < 400 {
				return errors.New("unexpected download relay redirect")
			}
			response.Header.Del("Cache-Control")
			response.Header.Del("Referrer-Policy")
			return nil
		},
	}
	server := &http.Server{
		Addr:              *listen,
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       60 * time.Second,
		TLSConfig: &tls.Config{
			MinVersion: tls.VersionTLS12,
			GetCertificate: func(*tls.ClientHelloInfo) (*tls.Certificate, error) {
				return certificate.Load(), nil
			},
		},
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Cache-Control", "no-store")
			w.Header().Set("Referrer-Policy", "no-referrer")
			if !ticketPath.MatchString(r.URL.Path) || r.URL.RawQuery != "" || r.URL.RawPath != "" {
				http.NotFound(w, r)
				return
			}
			if r.Method != http.MethodGet && r.Method != http.MethodHead {
				w.Header().Set("Allow", "GET, HEAD")
				http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
				return
			}
			proxy.ServeHTTP(w, r)
		}),
	}
	log.Fatal(server.ListenAndServeTLS("", ""))
}
