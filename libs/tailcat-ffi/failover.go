package main

import (
	"context"
	"errors"
	"fmt"
	"net"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/tailscale/tailcat"
	"tailscale.com/tailcfg"
	"tailscale.com/types/key"
	"tailscale.com/types/logger"
)

// A pinned relay region is only a preference, not a hard dependency. When it
// stops answering, startup and the serving watchdog fall back to the fastest
// reachable region in the DERP map and persist the new home region.
const (
	// regionProbeTimeout bounds one candidate relay probe. Probes run in
	// parallel, so switching does not multiply this by the number of regions.
	regionProbeTimeout = 4 * time.Second
	// failoverStartTimeout bounds starting a replacement server after its
	// relay already passed a probe.
	failoverStartTimeout = 20 * time.Second
	// serveStartupBudget leaves room for the DERP map fetch, the pinned
	// region probe, and a parallel fallback probe before Start.
	serveStartupBudget = 2 * startupTimeout

	// relayHealthInterval is the steady gap between end-to-end relays checks
	// performed by the serving watchdog, independent of share-page visibility.
	relayHealthInterval = 20 * time.Second
	// relayHealthRetry is the shorter gap after one failed health probe, so a
	// real outage is confirmed quickly while a single lost packet does not
	// change the address.
	relayHealthRetry = 3 * time.Second
	// relayHealthFailures is how many consecutive end-to-end failures happen
	// before switching. One failure is retried quickly; two switch.
	relayHealthFailures = 2
	// relaySwitchRetryMin/Max bound repeated failover attempts while no
	// region is reachable. The watchdog never gives up.
	relaySwitchRetryMin = 10 * time.Second
	relaySwitchRetryMax = 60 * time.Second
	// relayHealthProbeTimeout cuts off a blackholed meow probe sooner than
	// the client's own 10s ping timeout.
	relayHealthProbeTimeout = 8 * time.Second
)

// probeRegionFn is replaceable in tests. It returns the measured probe
// latency on success. The default performs the same DERP handshake that
// prepareServer has always used, so reachability semantics are unchanged.
var probeRegionFn = func(ctx context.Context, region *tailcfg.DERPRegion, identity key.NodePrivate) (time.Duration, error) {
	start := time.Now()
	err := probeDERP(ctx, region, identity)
	return time.Since(start), err
}

type regionProbeResult struct {
	region  *tailcfg.DERPRegion
	latency time.Duration
	err     error
}

// regionHostKey identifies a region by its relay nodes (hostname and DERP
// port). Saved regions from a tailcat address have their region ID
// renumbered to 1 when decoded, so IDs cannot be compared across the saved
// key file and a freshly fetched DERP map; hostnames can.
func regionHostKey(region *tailcfg.DERPRegion) string {
	if region == nil {
		return ""
	}
	hosts := make([]string, 0, len(region.Nodes))
	for _, node := range region.Nodes {
		if node == nil || node.STUNOnly {
			continue
		}
		hosts = append(hosts, fmt.Sprintf("%s:%d", strings.ToLower(strings.TrimSpace(node.HostName)), node.DERPPort))
	}
	sort.Strings(hosts)
	return strings.Join(hosts, ",")
}

func sameRegionHosts(a, b []*tailcfg.DERPRegion) bool {
	if len(a) == 0 || len(b) == 0 {
		return false
	}
	ka := regionHostKey(a[0])
	return ka != "" && ka == regionHostKey(b[0])
}

// canonicalDERPRegion maps a region saved inside a tailcat address back to its
// entry in the freshly fetched DERP map, restoring the real RegionID and
// fields (such as RegionCode) that the address encoding elides.
func canonicalDERPRegion(dm *tailcfg.DERPMap, saved *tailcfg.DERPRegion) *tailcfg.DERPRegion {
	if dm == nil || saved == nil {
		return nil
	}
	if r := dm.Regions[saved.RegionID]; r != nil && regionHostKey(r) == regionHostKey(saved) {
		return r
	}
	for _, r := range dm.Regions {
		if regionHostKey(r) == regionHostKey(saved) {
			return r
		}
	}
	return nil
}

func regionLabel(region *tailcfg.DERPRegion) string {
	if region == nil {
		return "unknown"
	}
	host := ""
	for _, node := range region.Nodes {
		if node != nil && node.HostName != "" && !node.STUNOnly {
			host = node.HostName
			break
		}
	}
	label := strings.TrimSpace(region.RegionCode)
	switch {
	case label != "" && host != "":
		return fmt.Sprintf("%s/%s", label, host)
	case label != "":
		return label
	case host != "":
		return host
	default:
		return fmt.Sprintf("region %d", region.RegionID)
	}
}

// probeRegions probes every region concurrently. Each probe is bounded by
// regionProbeTimeout (or the parent context, whichever is sooner).
func probeRegions(ctx context.Context, regions []*tailcfg.DERPRegion, identity key.NodePrivate) []regionProbeResult {
	results := make([]regionProbeResult, len(regions))
	var wg sync.WaitGroup
	for i, region := range regions {
		wg.Add(1)
		go func(i int, region *tailcfg.DERPRegion) {
			defer wg.Done()
			pctx, cancel := context.WithTimeout(ctx, regionProbeTimeout)
			defer cancel()
			latency, err := probeRegionFn(pctx, region, identity)
			results[i] = regionProbeResult{region: region, latency: latency, err: err}
		}(i, region)
	}
	wg.Wait()
	return results
}

// selectStartupRegion keeps the saved/requested home region whenever it is
// reachable. If it is not, every other region in the map is probed and the
// fastest reachable one wins. With no pin, all regions are candidates.
func selectStartupRegion(ctx context.Context, dm *tailcfg.DERPMap, saved *tailcfg.DERPRegion, regionID tailcfg.DERPRegionID, identity key.NodePrivate) (*tailcfg.DERPRegion, error) {
	if dm == nil {
		return nil, errors.New("DERP map fetch: invalid DERP map")
	}
	var pin *tailcfg.DERPRegion
	if saved != nil {
		if !validDERPRegion(saved) {
			return nil, errors.New("DERP relay/bootstrap: invalid or insecure relay configuration")
		}
		pin = saved
	} else if regionID != 0 {
		r, ok := dm.Regions[regionID]
		if !ok {
			return nil, errors.New("DERP map fetch: requested region is missing")
		}
		pin = r
	}
	if pin != nil {
		if canonical := canonicalDERPRegion(dm, pin); canonical != nil {
			pin = canonical
		}
	}

	var pinErr error
	if pin != nil {
		pctx, cancel := context.WithTimeout(ctx, regionProbeTimeout)
		latency, err := probeRegionFn(pctx, pin, identity)
		cancel()
		if err == nil {
			logf("relay region %s selected (pinned, latency %v)", regionLabel(pin), latency.Round(time.Millisecond))
			return pin, nil
		}
		pinErr = err
		logf("pinned relay region %s unreachable: %v; probing other regions", regionLabel(pin), err)
		if ctx.Err() != nil {
			return nil, pinErr
		}
	}

	candidates := make([]*tailcfg.DERPRegion, 0, len(dm.Regions))
	for id, region := range dm.Regions {
		if region == nil {
			continue
		}
		if pin != nil && (id == pin.RegionID || sameRegionHosts([]*tailcfg.DERPRegion{region}, []*tailcfg.DERPRegion{pin})) {
			continue
		}
		candidates = append(candidates, region)
	}
	sort.Slice(candidates, func(i, j int) bool { return candidates[i].RegionID < candidates[j].RegionID })
	if len(candidates) == 0 {
		if pinErr != nil {
			return nil, pinErr
		}
		return nil, errors.New("DERP relay/bootstrap: no relay region in DERP map")
	}

	results := probeRegions(ctx, candidates, identity)
	reachable := make([]regionProbeResult, 0, len(results))
	for _, res := range results {
		if res.err != nil {
			logf("relay probe region %s failed: %v", regionLabel(res.region), res.err)
			continue
		}
		logf("relay probe region %s reachable in %v", regionLabel(res.region), res.latency.Round(time.Millisecond))
		reachable = append(reachable, res)
	}
	if len(reachable) == 0 {
		if pinErr != nil {
			return nil, pinErr
		}
		for _, res := range results {
			if res.err != nil {
				return nil, res.err
			}
		}
		return nil, errors.New("DERP relay/bootstrap: no reachable relay region")
	}
	sort.Slice(reachable, func(i, j int) bool {
		if reachable[i].latency != reachable[j].latency {
			return reachable[i].latency < reachable[j].latency
		}
		return reachable[i].region.RegionID < reachable[j].region.RegionID
	})
	best := reachable[0]
	logf("relay failover selected %s (id %d, latency %v)", regionLabel(best.region), best.region.RegionID, best.latency.Round(time.Millisecond))
	return best.region, nil
}

// serveSpec holds everything needed to rebuild the server on a different
// relay while keeping the same node identity and pre-shared key. The node
// key and PSK stay fixed; only the embedded DERP region in the address
// changes, so clients see a new address string.
type serveSpec struct {
	keyPath    string
	key        key.NodePrivate
	preshared  tailcat.PresharedKey
	allow      func(key.NodePublic) bool
	target     string
	token      []byte
	source     string
	probeKey   key.NodePrivate
	identities *peerRegistry
}

func (spec *serveSpec) newServer(region *tailcfg.DERPRegion, regionID tailcfg.DERPRegionID, conns *incomingConnections) *tailcat.Server {
	s := &tailcat.Server{
		Key:          spec.key,
		PresharedKey: spec.preshared,
		RegionID:     regionID,
		Region:       region,
		Logf:         logger.Discard,
		AllowClient:  spec.allow,
	}
	target := spec.target
	token := spec.token
	identities := spec.identities
	s.OnTCP = func(port uint16) func(net.Conn) {
		if port != 21118 {
			return nil
		}
		return func(c net.Conn) {
			peer, ok := s.PeerKey(c.RemoteAddr())
			if !ok {
				c.Close()
				return
			}
			address, err := identities.address(peer)
			if err != nil {
				c.Close()
				return
			}
			proxyToLocal(c, target, token, address, conns)
		}
	}
	return s
}

func savePinnedRegion(keyPath, source string, addr tailcat.Addr) {
	pk, _, err := loadOrCreateKey(keyPath)
	if err != nil {
		logf("relay failover: could not read saved key: %v", err)
		return
	}
	ci, err := tailcat.ParseAddr(addr)
	if err != nil {
		logf("relay failover: could not parse updated address: %v", err)
		return
	}
	pk.Public = ci
	if source != tailcat.DefaultDERPMapURL {
		pk.DERPMapURL = source
	} else {
		pk.DERPMapURL = ""
	}
	if err := saveJSON(keyPath, pk); err != nil {
		logf("relay failover: save key: %v", err)
	}
}

func sleepCtx(ctx context.Context, d time.Duration) bool {
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return false
	case <-timer.C:
		return true
	}
}

// startFailoverLocked launches the serving watchdog. mu must be held.
func startFailoverLocked(gen uint64, spec *serveSpec, addr tailcat.Addr) {
	stopFailoverLocked()
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	failoverCancel = cancel
	failoverDone = done
	go relayWatchdog(ctx, gen, spec, addr, done)
}

// stopFailoverLocked cancels the watchdog without waiting: callers release mu
// first and wait on the done channel captured beforehand. mu must be held.
func stopFailoverLocked() {
	if failoverCancel != nil {
		failoverCancel()
		failoverCancel = nil
	}
	failoverDone = nil
}

// relayWatchdog checks the controlled tunnel end to end while it runs. When
// the current relay stops carrying the meow handshake for two consecutive
// probes, it rebuilds the server on the fastest reachable region from a fresh
// DERP map, persists the new home region, and keeps retrying with backoff
// until some region works. It stops only when its context is cancelled by
// TcStopServe or a new serve.
func relayWatchdog(ctx context.Context, gen uint64, spec *serveSpec, addr tailcat.Addr, done chan struct{}) {
	defer close(done)
	failures := 0
	nextWait := relayHealthInterval
	switchBackoff := relaySwitchRetryMin
	for {
		if !sleepCtx(ctx, nextWait) {
			return
		}
		pctx, cancel := context.WithTimeout(ctx, relayHealthProbeTimeout)
		_, err := probeOnce(pctx, addr, spec.probeKey, spec.source)
		cancel()
		if ctx.Err() != nil {
			return
		}
		if err == nil {
			if failures > 0 {
				logf("relay health recovered on current region")
			}
			failures = 0
			nextWait = relayHealthInterval
			switchBackoff = relaySwitchRetryMin
			continue
		}
		failures++
		logf("relay health probe failed (%d/%d) on current region", failures, relayHealthFailures)
		if failures < relayHealthFailures {
			nextWait = relayHealthRetry
			continue
		}
		newAddr, ok := attemptRelayFailover(ctx, gen, spec, addr)
		if ctx.Err() != nil {
			return
		}
		if ok {
			if newAddr != "" {
				addr = newAddr
			}
			failures = 0
			nextWait = relayHealthInterval
			switchBackoff = relaySwitchRetryMin
			continue
		}
		nextWait = switchBackoff
		switchBackoff *= 2
		if switchBackoff > relaySwitchRetryMax {
			switchBackoff = relaySwitchRetryMax
		}
	}
}

func startReplacementServer(ctx context.Context, spec *serveSpec, region *tailcfg.DERPRegion) (*tailcat.Server, *incomingConnections, error) {
	conns := &incomingConnections{}
	s := spec.newServer(region, region.RegionID, conns)
	sctx, cancel := context.WithTimeout(ctx, failoverStartTimeout)
	defer cancel()
	if err := s.StartContext(sctx); err != nil {
		conns.close()
		if closeErr := s.Close(); closeErr != nil {
			logf("relay failover: cleanup failed server: %v", closeErr)
		}
		return nil, nil, err
	}
	return s, conns, nil
}

// attemptRelayFailover rebuilds the server on the fastest reachable region
// that is not the current (failing) region. It returns the new address and
// true once the swap is installed. Returning ("", true) means the attempt was
// cancelled because the serve was stopped or replaced; callers should stop.
func attemptRelayFailover(ctx context.Context, gen uint64, spec *serveSpec, currentAddr tailcat.Addr) (tailcat.Addr, bool) {
	if ctx.Err() != nil {
		return "", true
	}
	mctx, cancel := context.WithTimeout(ctx, startupTimeout)
	dm, err := fetchDERPMap(mctx, spec.source, "server")
	cancel()
	if err != nil {
		if ctx.Err() == nil {
			logf("relay failover: DERP map fetch failed: %v", err)
		}
		return "", false
	}
	var current *tailcfg.DERPRegion
	if ci, err := tailcat.ParseAddr(currentAddr); err == nil && len(ci.Region) > 0 {
		current = ci.Region[0]
		if canonical := canonicalDERPRegion(dm, current); canonical != nil {
			current = canonical
		}
	}
	candidates := make([]*tailcfg.DERPRegion, 0, len(dm.Regions))
	for id, region := range dm.Regions {
		if region == nil {
			continue
		}
		if current != nil && (id == current.RegionID || sameRegionHosts([]*tailcfg.DERPRegion{region}, []*tailcfg.DERPRegion{current})) {
			continue
		}
		candidates = append(candidates, region)
	}
	sort.Slice(candidates, func(i, j int) bool { return candidates[i].RegionID < candidates[j].RegionID })
	if len(candidates) == 0 {
		logf("relay failover: no alternative region in DERP map")
		return "", false
	}
	results := probeRegions(ctx, candidates, spec.probeKey)
	if ctx.Err() != nil {
		return "", true
	}
	reachable := make([]regionProbeResult, 0, len(results))
	for _, res := range results {
		if res.err != nil {
			logf("relay failover: region %s unreachable: %v", regionLabel(res.region), res.err)
			continue
		}
		logf("relay failover: region %s reachable in %v", regionLabel(res.region), res.latency.Round(time.Millisecond))
		reachable = append(reachable, res)
	}
	if len(reachable) == 0 {
		logf("relay failover: no reachable alternative region; will retry")
		return "", false
	}
	sort.Slice(reachable, func(i, j int) bool {
		if reachable[i].latency != reachable[j].latency {
			return reachable[i].latency < reachable[j].latency
		}
		return reachable[i].region.RegionID < reachable[j].region.RegionID
	})
	for _, candidate := range reachable {
		if ctx.Err() != nil {
			return "", true
		}
		newServer, conns, err := startReplacementServer(ctx, spec, candidate.region)
		if err != nil {
			logf("relay failover: starting region %s failed: %v", regionLabel(candidate.region), err)
			continue
		}
		newAddr := newServer.TailcatAddr()

		mu.Lock()
		if serveGen != gen || server == nil {
			mu.Unlock()
			conns.close()
			if closeErr := newServer.Close(); closeErr != nil {
				logf("relay failover: cleanup stale server: %v", closeErr)
			}
			return "", true
		}
		oldServer := server
		oldConns := serverConns
		oldRegion := server.Region
		server = newServer
		serverConns = conns
		serveStartedAt = time.Now()
		clearLastInitErrLocked()
		stopSelfProbeLocked()
		startSelfProbeLocked(newAddr, spec.probeKey, spec.source)
		mu.Unlock()

		if oldConns != nil {
			oldConns.close()
		}
		if oldServer != nil {
			if closeErr := oldServer.Close(); closeErr != nil {
				logf("relay failover: closing old server: %v", closeErr)
			}
		}
		savePinnedRegion(spec.keyPath, spec.source, newAddr)
		logf("relay failover: switched home region %s -> %s; address changed", regionLabel(oldRegion), regionLabel(candidate.region))
		return newAddr, true
	}
	return "", false
}
