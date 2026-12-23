package main

import (
	"context"
	"crypto/x509"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/tailscale/tailcat"
	"tailscale.com/derp"
	"tailscale.com/derp/derphttp"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/net/netmon"
	"tailscale.com/net/netns"
	"tailscale.com/tailcfg"
	"tailscale.com/types/key"
	"tailscale.com/types/logger"
)

const startupTimeout = 10 * time.Second

func derpMapSource(source string) (string, error) {
	source = strings.TrimSpace(source)
	if source == "" {
		return tailcat.DefaultDERPMapURL, nil
	}
	u, err := url.Parse(source)
	if err != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil || u.Fragment != "" || u.Opaque != "" {
		return "", errors.New("DERP map configuration: use an HTTPS URL without credentials or fragment")
	}
	if port := u.Port(); port != "" {
		n, err := strconv.Atoi(port)
		if err != nil || n < 1 || n > 65535 {
			return "", errors.New("DERP map configuration: invalid HTTPS port")
		}
	}
	return u.String(), nil
}

// Upstream DERP errors sometimes discard their wrapped causes. Only return
// fixed classifications; URLs, response bodies, and pairing secrets stay private.
func transportError(ctx context.Context, stage string, err error) error {
	detail := "connection failed"
	var netErr net.Error
	var dnsErr *net.DNSError
	var unknownAuthority x509.UnknownAuthorityError
	var hostname x509.HostnameError
	var invalidCert x509.CertificateInvalidError
	message := strings.ToLower(err.Error())
	switch {
	case errors.Is(ctx.Err(), context.DeadlineExceeded), errors.Is(err, context.DeadlineExceeded), errors.As(err, &netErr) && netErr.Timeout(), strings.Contains(message, "deadline exceeded"), strings.Contains(message, "i/o timeout"):
		detail = "timeout"
	case errors.Is(ctx.Err(), context.Canceled), errors.Is(err, context.Canceled):
		detail = "cancelled"
	case errors.Is(err, syscall.ECONNREFUSED), strings.Contains(message, "connection refused"), strings.Contains(message, "actively refused"):
		detail = "connection refused"
	case errors.As(err, &dnsErr), strings.Contains(message, "no such host"):
		detail = "DNS lookup failed"
	case errors.As(err, &unknownAuthority), errors.As(err, &hostname), errors.As(err, &invalidCert), strings.Contains(message, "x509:"), strings.Contains(message, "certificate"):
		detail = "TLS certificate validation failed"
	}
	return fmt.Errorf("%s: %s", stage, detail)
}

func validDERPRegion(region *tailcfg.DERPRegion) bool {
	if region == nil || !region.RegionID.IsValid() || len(region.Nodes) == 0 {
		return false
	}
	hasRelay := false
	for _, node := range region.Nodes {
		if node == nil || node.RegionID != region.RegionID || node.HostName == "" || strings.ContainsAny(node.HostName, "/?#@ \t\r\n") || node.InsecureForTests || node.DERPPort < 0 || node.DERPPort > 65535 {
			return false
		}
		hasRelay = hasRelay || !node.STUNOnly
	}
	return hasRelay
}

func fetchDERPMap(ctx context.Context, source, mode string) (*tailcfg.DERPMap, error) {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, source, nil)
	if err != nil {
		return nil, errors.New("DERP map configuration: invalid HTTPS URL")
	}
	request.Header.Set("Tailcat-Mode", mode)
	client := &http.Client{
		Timeout: startupTimeout,
		CheckRedirect: func(request *http.Request, previous []*http.Request) error {
			if _, err := derpMapSource(request.URL.String()); err != nil {
				return errors.New("unsafe DERP map redirect")
			}
			if len(previous) >= 10 {
				return errors.New("too many DERP map redirects")
			}
			return nil
		},
	}
	response, err := client.Do(request)
	if err != nil {
		return nil, transportError(ctx, "DERP map fetch", err)
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("DERP map fetch: HTTP %d", response.StatusCode)
	}
	const maxMapSize = 8 << 20
	body, err := io.ReadAll(io.LimitReader(response.Body, maxMapSize+1))
	if err != nil {
		return nil, transportError(ctx, "DERP map fetch", err)
	}
	var dm tailcfg.DERPMap
	if len(body) > maxMapSize || json.Unmarshal(body, &dm) != nil || len(dm.Regions) == 0 {
		return nil, errors.New("DERP map fetch: invalid DERP map")
	}
	for id, region := range dm.Regions {
		if !validDERPRegion(region) || id != region.RegionID {
			return nil, errors.New("DERP map fetch: invalid DERP map")
		}
	}
	return &dm, nil
}

// clientStartupTimeout bounds one controller-side forward attempt (probe,
// failover selection and the tunnel handshake). Rust passes the 18s connect
// timeout, which must cover probing a dead home region plus a fallback relay.
const clientStartupTimeout = 2 * startupTimeout

// clientMapFetchTimeout caps the DERP map fetch during client-side relay
// failover. The controller-side budget is: pinned probe (4s) + map fetch (4s)
// + candidate probes (4s) = 12s, leaving ~6s of Rust's 18s CONNECT_TIMEOUT for
// the actual tunnel handshake. Using startupTimeout (10s) here would consume
// the whole 18s budget before the handshake even starts.
const clientMapFetchTimeout = 4 * time.Second

type clientRelayChoice struct {
	pinned   *tailcfg.DERPRegion
	chosen   *tailcfg.DERPRegion
	pinErr   error
	switched bool
}

// selectClientRelay picks the relay region for the controlling side. The
// region embedded in the peer address is probed first. If it does not answer,
// every other region in the DERP map is probed concurrently and the fastest
// reachable region replaces the embedded one, keeping the peer's identity and
// pre-shared key. Tailcat relays through the single home region a peer is
// attached to, so the peer must also be served on the chosen region (for
// example after its own relay failover); DialTCPPort reports when it is not.
func selectClientRelay(ctx context.Context, ci *tailcat.ConnInfo, source, mode string, identity key.NodePrivate) (clientRelayChoice, error) {
	var choice clientRelayChoice
	var dm *tailcfg.DERPMap
	if len(ci.Region) == 0 {
		var err error
		dm, err = fetchDERPMap(ctx, source, mode)
		if err != nil {
			return choice, err
		}
		if ci.RegionID != -1 && dm.Regions[ci.RegionID] == nil {
			return choice, errors.New("DERP map fetch: requested region is missing")
		}
		if err := ci.Expand(ctx, dm); err != nil {
			return choice, transportError(ctx, "DERP relay selection", err)
		}
	}
	if len(ci.Region) == 0 {
		return choice, errors.New("DERP relay/bootstrap: no relay in address")
	}
	for _, region := range ci.Region {
		if !validDERPRegion(region) {
			return choice, errors.New("DERP relay/bootstrap: invalid or insecure relay configuration")
		}
	}
	pinned := ci.Region[0]
	if canonical := canonicalDERPRegion(dm, pinned); canonical != nil {
		pinned = canonical
	}
	choice.pinned = pinned

	// Keep the previous behavior and latency when the peer's embedded region
	// answers, and only fetch the map when a fallback is actually needed.
	pctx, cancel := context.WithTimeout(ctx, regionProbeTimeout)
	latency, err := probeRegionFn(pctx, pinned, identity)
	cancel()
	if err == nil {
		logf("client relay region %s selected (pinned, latency %v)", regionLabel(pinned), latency.Round(time.Millisecond))
		ci.Region = []*tailcfg.DERPRegion{pinned}
		choice.chosen = pinned
		return choice, nil
	}
	choice.pinErr = err
	logf("client pinned relay region %s unreachable: %v; probing other regions", regionLabel(pinned), err)
	if ctx.Err() != nil {
		return choice, transportError(ctx, "DERP relay/bootstrap", ctx.Err())
	}

	if dm == nil {
		mctx, mcancel := context.WithTimeout(ctx, clientMapFetchTimeout)
		var mapErr error
		dm, mapErr = fetchDERPMap(mctx, source, mode)
		mcancel()
		if mapErr != nil {
			logf("client relay failover: DERP map fetch failed: %v", mapErr)
			if ctx.Err() != nil {
				return choice, transportError(ctx, "DERP relay/bootstrap", ctx.Err())
			}
			return choice, mapErr
		}
	}
	if canonical := canonicalDERPRegion(dm, pinned); canonical != nil {
		pinned = canonical
		choice.pinned = pinned
	}
	candidates := make([]*tailcfg.DERPRegion, 0, len(dm.Regions))
	for id, region := range dm.Regions {
		if region == nil {
			continue
		}
		if id == pinned.RegionID || sameRegionHosts([]*tailcfg.DERPRegion{region}, []*tailcfg.DERPRegion{pinned}) {
			continue
		}
		candidates = append(candidates, region)
	}
	sort.Slice(candidates, func(i, j int) bool { return candidates[i].RegionID < candidates[j].RegionID })
	if len(candidates) == 0 {
		logf("client relay failover: no alternative region in DERP map")
		return choice, err
	}
	results := probeRegions(ctx, candidates, identity)
	if ctx.Err() != nil {
		return choice, transportError(ctx, "DERP relay/bootstrap", ctx.Err())
	}
	reachable := make([]regionProbeResult, 0, len(results))
	for _, res := range results {
		if res.err != nil {
			logf("client relay failover: region %s unreachable: %v", regionLabel(res.region), res.err)
			continue
		}
		logf("client relay failover: region %s reachable in %v", regionLabel(res.region), res.latency.Round(time.Millisecond))
		reachable = append(reachable, res)
	}
	if len(reachable) == 0 {
		logf("client relay failover: no reachable alternative region")
		if ctx.Err() != nil {
			return choice, transportError(ctx, "DERP relay/bootstrap", ctx.Err())
		}
		return choice, err
	}
	sort.Slice(reachable, func(i, j int) bool {
		if reachable[i].latency != reachable[j].latency {
			return reachable[i].latency < reachable[j].latency
		}
		return reachable[i].region.RegionID < reachable[j].region.RegionID
	})
	best := reachable[0].region
	ci.Region = []*tailcfg.DERPRegion{best}
	choice.chosen = best
	choice.switched = true
	logf("client relay failover: switched relay region %s -> %s (latency %v)", regionLabel(pinned), regionLabel(best), reachable[0].latency.Round(time.Millisecond))
	return choice, nil
}

func probeDERP(ctx context.Context, region *tailcfg.DERPRegion, identity key.NodePrivate) error {
	if insecure, _ := strconv.ParseBool(os.Getenv("TS_DEBUG_USE_DERP_HTTP")); insecure {
		return errors.New("DERP relay/bootstrap: insecure HTTP override is enabled")
	}
	// Tailcat has no system TUN routes to bypass; match its engine/netcheck setup.
	netns.SetEnabled(false)
	client := derphttp.NewRegionClient(identity, logger.Discard, netmon.NewStatic(), func() *tailcfg.DERPRegion { return region })
	defer client.Close()
	if err := client.Connect(ctx); err != nil {
		return transportError(ctx, "DERP relay/bootstrap", err)
	}
	stop := context.AfterFunc(ctx, func() { client.Close() })
	defer stop()
	message, err := client.Recv()
	if err != nil {
		return transportError(ctx, "DERP relay/bootstrap", err)
	}
	if _, ok := message.(derp.ServerInfoMessage); !ok {
		return errors.New("DERP relay/bootstrap: invalid handshake response")
	}
	return nil
}

func prepareServer(ctx context.Context, server *tailcat.Server, source string) error {
	server.DERPMapURL = source
	if server.Key.IsZero() {
		server.Key = key.NewNode()
	}
	saved := server.Region
	if saved != nil && !validDERPRegion(saved) {
		return errors.New("DERP relay/bootstrap: invalid or insecure relay configuration")
	}
	dm, mapErr := fetchDERPMap(ctx, source, "server")
	if mapErr != nil {
		// A saved region can still start without a fresh map, but there is
		// no candidate list to fail over to in that case.
		if saved == nil {
			return mapErr
		}
		pctx, cancel := context.WithTimeout(ctx, regionProbeTimeout)
		_, err := probeRegionFn(pctx, saved, server.Key)
		cancel()
		if err != nil {
			return err
		}
		return nil
	}
	region, err := selectStartupRegion(ctx, dm, saved, server.RegionID, server.Key)
	if err != nil {
		return err
	}
	server.Region = region
	server.RegionID = region.RegionID
	return nil
}

// Keep network work outside clientCache's global lock, and initialize once per
// cached tunnel so another session can reuse its established direct path.
type configuredClient struct {
	*tailcat.Client
	mu       sync.Mutex
	ready    bool
	relayPin string
	relayTo  string
}

func (client *configuredClient) prepare(ctx context.Context) error {
	client.mu.Lock()
	defer client.mu.Unlock()
	if client.ready {
		return nil
	}
	ci, err := tailcat.ParseAddr(client.Server)
	if err != nil {
		return errors.New("peer tunnel: invalid address")
	}
	if client.Key.IsZero() {
		client.Key = key.NewNode()
	}
	choice, err := selectClientRelay(ctx, &ci, client.DERPMapURL, "client", client.Key)
	if err != nil {
		return err
	}
	client.Server = ci.Addr()
	client.relayPin, client.relayTo = "", ""
	if choice.switched {
		client.relayPin = regionLabel(choice.pinned)
		client.relayTo = regionLabel(choice.chosen)
	}
	client.ready = true
	return nil
}

func (client *configuredClient) failoverLabels() (string, string) {
	client.mu.Lock()
	defer client.mu.Unlock()
	return client.relayPin, client.relayTo
}

func (client *configuredClient) DialTCPPort(ctx context.Context, port uint16) (net.Conn, error) {
	if err := client.prepare(ctx); err != nil {
		return nil, err
	}
	pin, fallback := client.failoverLabels()
	conn, err := client.Client.DialTCPPort(ctx, port)
	if err != nil {
		if fallback != "" {
			return nil, fmt.Errorf("DERP relay/bootstrap: home relay region %s is unreachable; switched to reachable relay region %s, but the peer did not answer there (the peer must also be served on %s): %v", pin, fallback, fallback, transportError(ctx, "peer tunnel", err))
		}
		return nil, transportError(ctx, "peer tunnel", err)
	}
	return conn, nil
}

func (client *configuredClient) DiscoPing(ctx context.Context) (*ipnstate.PingResult, error) {
	if err := client.prepare(ctx); err != nil {
		return nil, err
	}
	result, err := client.Client.DiscoPing(ctx)
	if err != nil {
		return nil, transportError(ctx, "peer tunnel", err)
	}
	return result, nil
}
