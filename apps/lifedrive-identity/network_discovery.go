package main

import (
	"context"
	"errors"
	"net"
	"sort"
	"strings"
	"sync"
	"time"
)

type discoveredNetworkServer struct {
	Host string `json:"host"`
	Name string `json:"name"`
}
type networkDiscoveryResult struct {
	Servers []discoveredNetworkServer `json:"servers"`
	Partial bool                      `json:"partial"`
	At      time.Time                 `json:"-"`
}

// Called with s.mu held. Discovery never accepts a target range from a client:
// only private, directly attached broadcast LANs are eligible. A short cache
// and single-flight gate keep repeated sheet openings from flooding the LAN.
func (s *service) discoverNetworkDrives(u *user, d *device) (any, error) {
	if cached := s.networkDiscoveryCache; cached != nil && time.Since(cached.At) < 15*time.Second {
		return cached, nil
	}
	if s.networkDiscoveryBusy {
		return nil, errors.New("Network discovery is already running. Try again shortly.")
	}
	s.networkDiscoveryBusy = true
	s.mu.Unlock()
	result, err := discoverNetworkServers()
	s.mu.Lock()
	s.networkDiscoveryBusy = false
	if err == nil {
		s.networkDiscoveryCache = result
	}
	if s.fatal || u.State != "active" || !active(d) || !d.Manager {
		return nil, errors.New("device access revoked or not enrolled")
	}
	return result, err
}

func discoverNetworkServers() (*networkDiscoveryResult, error) {
	interfaces, err := net.Interfaces()
	if err != nil {
		return nil, errors.New("The node could not inspect its local network. Enter the server address manually.")
	}
	sort.Slice(interfaces, func(i, j int) bool { return interfaces[i].Index < interfaces[j].Index })
	targets := []string{}
	seen := map[string]bool{}
	partial := false
	for _, iface := range interfaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagBroadcast == 0 || iface.Flags&(net.FlagLoopback|net.FlagPointToPoint) != 0 {
			continue
		}
		// Software bridges and container networks are not nearby household devices.
		if strings.HasPrefix(iface.Name, "docker") || strings.HasPrefix(iface.Name, "veth") || strings.HasPrefix(iface.Name, "br-") || strings.HasPrefix(iface.Name, "virbr") {
			continue
		}
		addresses, e := iface.Addrs()
		if e != nil {
			partial = true
			continue
		}
		for _, address := range addresses {
			ip, subnet, e := net.ParseCIDR(address.String())
			if e != nil || !ip.IsPrivate() {
				continue
			}
			ipv4 := ip.To4()
			if ipv4 == nil {
				partial = true
				continue
			}
			ones, bits := subnet.Mask.Size()
			if bits != 32 || ones > 30 {
				continue
			}
			if ones < 24 {
				partial = true
			}
			// At most the node's local /24 per interface, never an entire /8 or /16.
			for last := 0; last < 256; last++ {
				candidate := net.IPv4(ipv4[0], ipv4[1], ipv4[2], byte(last)).To4()
				if !subnet.Contains(candidate) || candidate.Equal(subnet.IP) {
					continue
				}
				broadcast := true
				for i := 0; i < 4; i++ {
					if candidate[i]|subnet.Mask[i] != 255 {
						broadcast = false
						break
					}
				}
				if broadcast {
					continue
				}
				host := candidate.String()
				if seen[host] {
					continue
				}
				if len(targets) >= 1024 {
					partial = true
					continue
				}
				seen[host] = true
				targets = append(targets, host)
			}
		}
	}
	if len(targets) == 0 {
		return nil, errors.New("The node has no discoverable local IPv4 network. Enter the server address manually.")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()
	jobs := make(chan string, len(targets))
	for _, host := range targets {
		jobs <- host
	}
	close(jobs)
	found := make(chan discoveredNetworkServer, len(targets))
	var workers sync.WaitGroup
	for worker := 0; worker < 32; worker++ {
		workers.Add(1)
		go func() {
			defer workers.Done()
			for host := range jobs {
				if ctx.Err() != nil {
					return
				}
				dialer := net.Dialer{Timeout: 350 * time.Millisecond}
				conn, e := dialer.DialContext(ctx, "tcp4", net.JoinHostPort(host, "445"))
				if e != nil {
					continue
				}
				_ = conn.Close()
				// Reachability is only a shortcut, not an authenticated SMB connection.
				// Never send credentials during discovery; verify SMB when the user connects.
				name := host
				lookup, cancelLookup := context.WithTimeout(ctx, 250*time.Millisecond)
				names, e := net.DefaultResolver.LookupAddr(lookup, host)
				cancelLookup()
				if e == nil && len(names) > 0 {
					candidate := strings.TrimSuffix(names[0], ".")
					if label(candidate) {
						name = candidate
					}
				}
				found <- discoveredNetworkServer{Host: host, Name: name}
			}
		}()
	}
	workers.Wait()
	close(found)
	servers := []discoveredNetworkServer{}
	for server := range found {
		servers = append(servers, server)
	}
	sort.Slice(servers, func(i, j int) bool {
		if servers[i].Name == servers[j].Name {
			return servers[i].Host < servers[j].Host
		}
		return servers[i].Name < servers[j].Name
	})
	return &networkDiscoveryResult{Servers: servers, Partial: partial || ctx.Err() != nil, At: time.Now()}, nil
}

// Share enumeration uses the supplied credentials for this request only. It
// does not save a connection or password; network.add remains the save boundary.
func (s *service) listNetworkShares(u *user, d *device, v map[string]string) (any, error) {
	n := networkDrive{Host: strings.TrimSpace(v["host"]), Username: strings.TrimSpace(v["username"]), Domain: strings.TrimSpace(v["domain"])}
	if err := n.authentication(v); err != nil {
		return nil, err
	}
	if n.Host == "" || len(n.Host) > 253 || strings.ContainsAny(n.Host, "/\\@\x00\r\n ") {
		return nil, errors.New("Enter the server and your sign-in details first.")
	}
	if s.networkBusy >= 8 {
		return nil, errors.New("Network drives are busy. Try again shortly.")
	}
	s.networkBusy++
	s.mu.Unlock()
	result, err := networkShareNames(n, v["password"])
	s.mu.Lock()
	s.networkBusy--
	if s.fatal || u.State != "active" || !active(d) || !d.Manager {
		return nil, errors.New("device access revoked or not enrolled")
	}
	return result, err
}
func networkShareNames(n networkDrive, password string) (any, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	session, closeSession, err := connectNetworkSMB(ctx, n, password)
	if err != nil {
		return nil, err
	}
	defer closeSession()
	names, err := session.ListSharenames()
	if err != nil {
		return nil, errors.New("Cannot list shared folders. You can still enter a share name manually.")
	}
	shares := []string{}
	seen := map[string]bool{}
	for _, name := range names {
		if networkComponent(name) && !strings.HasSuffix(name, "$") && !seen[name] {
			shares = append(shares, name)
			seen[name] = true
		}
	}
	sort.Strings(shares)
	truncated := len(shares) > 256
	if truncated {
		shares = shares[:256]
	}
	return map[string]any{"shares": shares, "truncated": truncated}, nil
}
