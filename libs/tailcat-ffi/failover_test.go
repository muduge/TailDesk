package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"github.com/tailscale/tailcat"
	"tailscale.com/tailcfg"
	"tailscale.com/types/key"
	"tailscale.com/types/logger"
)

func failoverTestRegion(id int, code, host string) *tailcfg.DERPRegion {
	rid := tailcfg.DERPRegionID(id)
	return &tailcfg.DERPRegion{
		RegionID:   rid,
		RegionCode: code,
		RegionName: code,
		Nodes: []*tailcfg.DERPNode{{
			Name:     code + "a",
			RegionID: rid,
			HostName: host,
			IPv4:     "127.0.0.1",
			IPv6:     "none",
			DERPPort: 443,
			STUNPort: -1,
		}},
	}
}

func failoverTestMap() *tailcfg.DERPMap {
	return &tailcfg.DERPMap{Regions: map[tailcfg.DERPRegionID]*tailcfg.DERPRegion{
		301: failoverTestRegion(301, "nyc", "tc301a.ipn.dev"),
		302: failoverTestRegion(302, "sfo", "tc302a.ipn.dev"),
		303: failoverTestRegion(303, "fra", "tc303a.ipn.dev"),
		304: failoverTestRegion(304, "tok", "tc304a.ipn.dev"),
	}}
}

func stubRegionProbe(t *testing.T, fn func(ctx context.Context, region *tailcfg.DERPRegion, identity key.NodePrivate) (time.Duration, error)) {
	t.Helper()
	previous := probeRegionFn
	probeRegionFn = fn
	t.Cleanup(func() { probeRegionFn = previous })
}

func TestSelectStartupRegionFailsOverFromUnreachablePin(t *testing.T) {
	dm := failoverTestMap()
	var mu sync.Mutex
	probed := map[tailcfg.DERPRegionID]bool{}
	latencies := map[tailcfg.DERPRegionID]time.Duration{
		301: 120 * time.Millisecond,
		303: 90 * time.Millisecond,
		304: 40 * time.Millisecond,
	}
	stubRegionProbe(t, func(ctx context.Context, region *tailcfg.DERPRegion, identity key.NodePrivate) (time.Duration, error) {
		mu.Lock()
		probed[region.RegionID] = true
		mu.Unlock()
		if region.RegionID == 302 {
			return 0, errors.New("DERP relay/bootstrap: timeout")
		}
		return latencies[region.RegionID], nil
	})
	got, err := selectStartupRegion(context.Background(), dm, dm.Regions[302], 0, key.NewNode())
	if err != nil {
		t.Fatal(err)
	}
	if got.RegionID != 304 || got.RegionCode != "tok" {
		t.Fatalf("selected region %d (%s), want fastest reachable 304 (tok)", got.RegionID, got.RegionCode)
	}
	for _, id := range []tailcfg.DERPRegionID{301, 302, 303, 304} {
		if !probed[id] {
			t.Fatalf("region %d was not probed", id)
		}
	}
}

func TestSelectStartupRegionKeepsReachablePin(t *testing.T) {
	dm := failoverTestMap()
	var mu sync.Mutex
	probed := map[tailcfg.DERPRegionID]bool{}
	stubRegionProbe(t, func(ctx context.Context, region *tailcfg.DERPRegion, identity key.NodePrivate) (time.Duration, error) {
		mu.Lock()
		probed[region.RegionID] = true
		mu.Unlock()
		if region.RegionID == 302 {
			return 300 * time.Millisecond, nil
		}
		return 5 * time.Millisecond, nil
	})
	got, err := selectStartupRegion(context.Background(), dm, dm.Regions[302], 0, key.NewNode())
	if err != nil {
		t.Fatal(err)
	}
	if got.RegionID != 302 {
		t.Fatalf("ready pin changed to region %d", got.RegionID)
	}
	if len(probed) != 1 || !probed[302] {
		t.Fatalf("alternatives were probed despite a reachable pin: %v", probed)
	}
}

func TestSelectStartupRegionMatchesSavedAddressRegionByHost(t *testing.T) {
	dm := failoverTestMap()
	orig := tailcat.NewPrivateKey()
	ci := orig.Public
	ci.Region = []*tailcfg.DERPRegion{dm.Regions[302]}
	parsed, err := tailcat.ParseAddr(ci.Addr())
	if err != nil {
		t.Fatal(err)
	}
	if len(parsed.Region) != 1 || parsed.Region[0].RegionID == 302 {
		t.Fatalf("decoded saved region should be renumbered: %+v", parsed.Region)
	}
	stubRegionProbe(t, func(ctx context.Context, region *tailcfg.DERPRegion, identity key.NodePrivate) (time.Duration, error) {
		if region.RegionCode == "tok" {
			return 30 * time.Millisecond, nil
		}
		return 0, errors.New("DERP relay/bootstrap: timeout")
	})
	got, err := selectStartupRegion(context.Background(), dm, parsed.Region[0], parsed.RegionID, key.NewNode())
	if err != nil {
		t.Fatal(err)
	}
	if got.RegionID != 304 || got.RegionCode != "tok" {
		t.Fatalf("selected region %d (%s), want canonical map region 304 (tok)", got.RegionID, got.RegionCode)
	}
}

func TestSelectStartupRegionAllUnreachableKeepsPinError(t *testing.T) {
	dm := failoverTestMap()
	pinErr := errors.New("DERP relay/bootstrap: timeout")
	stubRegionProbe(t, func(ctx context.Context, region *tailcfg.DERPRegion, identity key.NodePrivate) (time.Duration, error) {
		if region.RegionID == 302 {
			return 0, pinErr
		}
		return 0, errors.New("DERP relay/bootstrap: connection refused")
	})
	_, err := selectStartupRegion(context.Background(), dm, dm.Regions[302], 0, key.NewNode())
	if err != pinErr {
		t.Fatalf("all-unreachable error = %v, want pinned error %v", err, pinErr)
	}
}

func TestPrepareServerFailsOverWithMap(t *testing.T) {
	orig := tailcat.NewPrivateKey()
	dm := failoverTestMap()
	ci := orig.Public
	ci.Region = []*tailcfg.DERPRegion{dm.Regions[302]}
	parsed, err := tailcat.ParseAddr(ci.Addr())
	if err != nil {
		t.Fatal(err)
	}
	maps := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		json.NewEncoder(w).Encode(dm)
	}))
	defer maps.Close()
	trustMapServer(t, maps)
	stubRegionProbe(t, func(ctx context.Context, region *tailcfg.DERPRegion, identity key.NodePrivate) (time.Duration, error) {
		switch region.RegionID {
		case 304:
			return 20 * time.Millisecond, nil
		case 302:
			return 0, errors.New("DERP relay/bootstrap: timeout")
		default:
			return 0, errors.New("DERP relay/bootstrap: connection refused")
		}
	})
	server := &tailcat.Server{Key: orig.Private, PresharedKey: orig.Public.PresharedKey, Region: parsed.Region[0], RegionID: parsed.RegionID}
	if err := prepareServer(context.Background(), server, maps.URL+"/map"); err != nil {
		t.Fatal(err)
	}
	if server.Region == nil || server.Region.RegionID != 304 || server.Region.RegionCode != "tok" {
		t.Fatalf("server region = %+v, want map region 304 (tok)", server.Region)
	}
	if server.RegionID != 304 {
		t.Fatalf("server RegionID = %d, want 304", server.RegionID)
	}
}

func TestRelayFailoverRebuildsServerOnReachableRegion(t *testing.T) {
	// Region 304 is a real local DERP relay; region 302 points at a closed
	// port. The saved home region is the dead one, so the watchdog path must
	// rebuild the server on the live region, persist the new pin, and return
	// a new address.
	live := testDERPRegion(t)
	liveID := tailcfg.DERPRegionID(304)
	live.RegionID = liveID
	live.RegionCode = "tok"
	live.RegionName = "tok"
	live.Nodes[0].RegionID = liveID
	live.Nodes[0].Name = "tok-live"
	dead := failoverTestRegion(302, "sfo", "127.0.0.1")
	dead.Nodes[0].DERPPort = 1
	dm := &tailcfg.DERPMap{Regions: map[tailcfg.DERPRegionID]*tailcfg.DERPRegion{302: dead, 304: live}}
	maps := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		json.NewEncoder(w).Encode(dm)
	}))
	defer maps.Close()
	trustMapServer(t, maps)

	serverKey := key.NewNode()
	probeKey := key.NewNode()
	psk := tailcat.NewPresharedKey()
	spec := &serveSpec{
		keyPath:    filepath.Join(t.TempDir(), "identity.key"),
		key:        serverKey,
		preshared:  psk,
		allow:      allowWithProbe(nil, probeKey.Public()),
		target:     "127.0.0.1:9",
		token:      make([]byte, localTokenSize),
		source:     maps.URL + "/map",
		probeKey:   probeKey,
		identities: &peerRegistry{},
	}
	ci := tailcat.ConnInfo{
		ServerPublic:      tailcat.NodePublic{NodePublic: serverKey.Public()},
		ServerDiscoPublic: tailcat.DiscoPublicForNode(serverKey),
		PresharedKey:      psk,
		Region:            []*tailcfg.DERPRegion{dead},
	}
	oldAddr := ci.Addr()

	mu.Lock()
	if server != nil {
		mu.Unlock()
		t.Fatal("server already running")
	}
	savedGen, savedStarted := serveGen, serveStartedAt
	serveGen = 42
	server = &tailcat.Server{} // never started: Close is a no-op
	serverConns = &incomingConnections{}
	mu.Unlock()
	closed := false
	t.Cleanup(func() {
		if !closed {
			_ = goStringFree(TcStopServe())
		}
		mu.Lock()
		server = nil
		serverConns = nil
		serveGen = savedGen
		serveStartedAt = savedStarted
		mu.Unlock()
	})

	ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()
	newAddr, ok := attemptRelayFailover(ctx, 42, spec, oldAddr)
	if !ok {
		t.Fatal("relay failover did not complete")
	}
	if newAddr == oldAddr {
		t.Fatal("failover address did not change after switching embedded relay region")
	}
	parsed, err := tailcat.ParseAddr(newAddr)
	if err != nil {
		t.Fatal(err)
	}
	if len(parsed.Region) == 0 || parsed.Region[0].Nodes[0].HostName != live.Nodes[0].HostName {
		t.Fatalf("new address does not embed the live region: %+v", parsed.Region)
	}
	if parsed.ServerPublic.NodePublic != serverKey.Public() {
		t.Fatal("failover changed the server node identity")
	}
	mu.Lock()
	gotRegion := server.Region
	mu.Unlock()
	if gotRegion == nil || gotRegion.RegionID != 304 || gotRegion.RegionCode != "tok" {
		t.Fatalf("active server region = %+v, want 304 (tok)", gotRegion)
	}
	pk, fresh, err := loadOrCreateKey(spec.keyPath)
	if err != nil || fresh {
		t.Fatalf("reading saved key after failover: %v fresh=%v", err, fresh)
	}
	if len(pk.Public.Region) == 0 || pk.Public.Region[0].Nodes[0].HostName != live.Nodes[0].HostName {
		t.Fatalf("saved pin was not updated to the live region: %+v", pk.Public.Region)
	}
	if got := goStringFree(TcStopServe()); got != "" {
		t.Fatalf("TcStopServe after failover = %q", got)
	}
	closed = true
}

func clientTestAddr(t *testing.T, region *tailcfg.DERPRegion) (tailcat.Addr, tailcat.ConnInfo) {
	t.Helper()
	orig := tailcat.NewPrivateKey()
	ci := orig.Public
	ci.Region = []*tailcfg.DERPRegion{region}
	addr := ci.Addr()
	parsed, err := tailcat.ParseAddr(addr)
	if err != nil {
		t.Fatal(err)
	}
	if len(parsed.Region) != 1 {
		t.Fatalf("parsed address has %d regions", len(parsed.Region))
	}
	return addr, ci
}

func TestSelectClientRelayFailsOverFromUnreachablePin(t *testing.T) {
	dm := failoverTestMap()
	addr, origCI := clientTestAddr(t, dm.Regions[302])
	maps := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if got := r.Header.Get("Tailcat-Mode"); got != "client" {
			t.Errorf("Tailcat-Mode = %q, want client", got)
		}
		json.NewEncoder(w).Encode(dm)
	}))
	defer maps.Close()
	trustMapServer(t, maps)

	var mu sync.Mutex
	probed := map[tailcfg.DERPRegionID]bool{}
	stubRegionProbe(t, func(ctx context.Context, region *tailcfg.DERPRegion, identity key.NodePrivate) (time.Duration, error) {
		host := regionHostKey(region)
		mu.Lock()
		if strings.Contains(host, "tc301a.") {
			probed[301] = true
		} else if strings.Contains(host, "tc302a.") {
			probed[302] = true
		} else if strings.Contains(host, "tc303a.") {
			probed[303] = true
		} else if strings.Contains(host, "tc304a.") {
			probed[304] = true
		}
		mu.Unlock()
		switch {
		case strings.Contains(host, "tc302a."):
			return 0, errors.New("DERP relay/bootstrap: timeout")
		case strings.Contains(host, "tc303a."):
			return 90 * time.Millisecond, nil
		case strings.Contains(host, "tc304a."):
			return 20 * time.Millisecond, nil
		default:
			return 0, errors.New("DERP relay/bootstrap: connection refused")
		}
	})

	parsed, err := tailcat.ParseAddr(addr)
	if err != nil {
		t.Fatal(err)
	}
	choice, err := selectClientRelay(context.Background(), &parsed, maps.URL+"/map", "client", key.NewNode())
	if err != nil {
		t.Fatal(err)
	}
	if !choice.switched || choice.chosen == nil || choice.chosen.RegionCode != "tok" {
		t.Fatalf("choice = %+v, want switched to fastest reachable region 304 (tok)", choice)
	}
	if choice.pinned == nil || choice.pinned.RegionCode != "sfo" {
		t.Fatalf("pinned region = %+v, want 302 (sfo)", choice.pinned)
	}
	if len(parsed.Region) != 1 || parsed.Region[0].Nodes[0].HostName != "tc304a.ipn.dev" {
		t.Fatalf("rewritten address region = %+v, want 304 (tok)", parsed.Region)
	}
	if parsed.ServerPublic.NodePublic != origCI.ServerPublic.NodePublic ||
		parsed.PresharedKey != origCI.PresharedKey ||
		parsed.ServerDiscoPublic != origCI.ServerDiscoPublic {
		t.Fatal("relay switch changed the peer identity or pre-shared key")
	}
	for _, id := range []tailcfg.DERPRegionID{301, 302, 303, 304} {
		if !probed[id] {
			t.Fatalf("region %d was not probed", id)
		}
	}
}

func TestPrepareClientRewritesAddressAndKeepsIdentity(t *testing.T) {
	dm := failoverTestMap()
	addr, origCI := clientTestAddr(t, dm.Regions[302])
	maps := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		json.NewEncoder(w).Encode(dm)
	}))
	defer maps.Close()
	trustMapServer(t, maps)
	stubRegionProbe(t, func(ctx context.Context, region *tailcfg.DERPRegion, identity key.NodePrivate) (time.Duration, error) {
		host := regionHostKey(region)
		switch {
		case strings.Contains(host, "tc302a."):
			return 0, errors.New("DERP relay/bootstrap: timeout")
		case strings.Contains(host, "tc304a."):
			return 15 * time.Millisecond, nil
		default:
			return 0, errors.New("DERP relay/bootstrap: connection refused")
		}
	})

	client := &configuredClient{Client: &tailcat.Client{
		Server:     addr,
		Key:        key.NewNode(),
		DERPMapURL: maps.URL + "/map",
		Logf:       logger.Discard,
	}}
	if err := client.prepare(context.Background()); err != nil {
		t.Fatal(err)
	}
	parsed, err := tailcat.ParseAddr(client.Server)
	if err != nil {
		t.Fatal(err)
	}
	if len(parsed.Region) != 1 || parsed.Region[0].Nodes[0].HostName != "tc304a.ipn.dev" {
		t.Fatalf("client server after failover = %+v, want region 304 (tok)", parsed.Region)
	}
	if parsed.ServerPublic != origCI.ServerPublic || parsed.PresharedKey != origCI.PresharedKey ||
		parsed.ServerDiscoPublic != origCI.ServerDiscoPublic {
		t.Fatal("client failover changed the peer identity or pre-shared key")
	}
	pin, fallback := client.failoverLabels()
	if !strings.Contains(pin, "sfo") || !strings.Contains(fallback, "tok") {
		t.Fatalf("failover labels = %q -> %q, want sfo -> tok", pin, fallback)
	}
}

func TestPrepareClientKeepsReachablePinWithoutMapFetch(t *testing.T) {
	dm := failoverTestMap()
	addr, _ := clientTestAddr(t, dm.Regions[302])
	var fetches atomic.Int32
	maps := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fetches.Add(1)
		json.NewEncoder(w).Encode(dm)
	}))
	defer maps.Close()
	trustMapServer(t, maps)
	stubRegionProbe(t, func(ctx context.Context, region *tailcfg.DERPRegion, identity key.NodePrivate) (time.Duration, error) {
		if !strings.Contains(regionHostKey(region), "tc302a.") {
			t.Errorf("alternative region %d probed despite reachable pin", region.RegionID)
		}
		return 25 * time.Millisecond, nil
	})
	client := &configuredClient{Client: &tailcat.Client{
		Server:     addr,
		Key:        key.NewNode(),
		DERPMapURL: maps.URL + "/map",
		Logf:       logger.Discard,
	}}
	if err := client.prepare(context.Background()); err != nil {
		t.Fatal(err)
	}
	parsed, err := tailcat.ParseAddr(client.Server)
	if err != nil {
		t.Fatal(err)
	}
	if len(parsed.Region) != 1 || parsed.Region[0].Nodes[0].HostName != "tc302a.ipn.dev" {
		t.Fatalf("client server = %+v, want unchanged pinned region 302", parsed.Region)
	}
	if fetches.Load() != 0 {
		t.Fatalf("map fetched %d times despite reachable pin", fetches.Load())
	}
	if pin, fallback := client.failoverLabels(); pin != "" || fallback != "" {
		t.Fatalf("unexpected failover labels %q -> %q", pin, fallback)
	}
}

func TestSelectClientRelayAllUnreachableKeepsPinError(t *testing.T) {
	dm := failoverTestMap()
	maps := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		json.NewEncoder(w).Encode(dm)
	}))
	defer maps.Close()
	trustMapServer(t, maps)
	pinErr := errors.New("DERP relay/bootstrap: timeout")
	stubRegionProbe(t, func(ctx context.Context, region *tailcfg.DERPRegion, identity key.NodePrivate) (time.Duration, error) {
		if strings.Contains(regionHostKey(region), "tc302a.") {
			return 0, pinErr
		}
		return 0, errors.New("DERP relay/bootstrap: connection refused")
	})
	addr, _ := clientTestAddr(t, dm.Regions[302])
	parsed, err := tailcat.ParseAddr(addr)
	if err != nil {
		t.Fatal(err)
	}
	_, err = selectClientRelay(context.Background(), &parsed, maps.URL+"/map", "client", key.NewNode())
	if err != pinErr {
		t.Fatalf("all-unreachable error = %v, want pinned error %v", err, pinErr)
	}
	if got := parsed.Region[0].Nodes[0].HostName; got != "tc302a.ipn.dev" {
		t.Fatalf("unreachable failover changed the address region to %q", got)
	}
}

func TestConfiguredClientFailoverReachesPeerOnAlternateRegion(t *testing.T) {
	live := testDERPRegion(t)
	liveID := tailcfg.DERPRegionID(304)
	live.RegionID = liveID
	live.RegionCode = "tok"
	live.RegionName = "tok"
	live.Nodes[0].RegionID = liveID
	live.Nodes[0].Name = "tok-live"
	dead := failoverTestRegion(302, "sfo", "tc302a.ipn.dev")
	dm := &tailcfg.DERPMap{Regions: map[tailcfg.DERPRegionID]*tailcfg.DERPRegion{302: dead, 304: live}}
	maps := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		json.NewEncoder(w).Encode(dm)
	}))
	defer maps.Close()
	trustMapServer(t, maps)

	identity := tailcat.NewPrivateKey()
	ci := identity.Public
	ci.Region = []*tailcfg.DERPRegion{dead}
	oldAddr := ci.Addr()

	host := &tailcat.Server{
		Key:          identity.Private,
		PresharedKey: identity.Public.PresharedKey,
		Region:       live,
		RegionID:     liveID,
		Logf:         logger.Discard,
		OnTCP: func(uint16) func(net.Conn) {
			return func(conn net.Conn) { defer conn.Close(); io.Copy(conn, conn) }
		},
	}
	stubRegionProbe(t, func(ctx context.Context, region *tailcfg.DERPRegion, identity key.NodePrivate) (time.Duration, error) {
		if region.Nodes[0].HostName == "127.0.0.1" && region.RegionCode == "tok" {
			return 20 * time.Millisecond, nil
		}
		return 0, errors.New("DERP relay/bootstrap: timeout")
	})
	ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()
	if err := host.StartContext(ctx); err != nil {
		if strings.Contains(err.Error(), "netmon.New") && (errors.Is(err, syscall.EPERM) || errors.Is(err, syscall.EACCES)) {
			t.Skipf("system route inspection unavailable in this sandbox: %v", err)
		}
		t.Fatal(err)
	}
	defer host.Close()

	client := &configuredClient{Client: &tailcat.Client{
		Server:     oldAddr,
		Key:        key.NewNode(),
		DERPMapURL: maps.URL + "/map",
		Logf:       logger.Discard,
	}}
	conn, err := client.DialTCPPort(ctx, 21118)
	if err != nil {
		t.Fatalf("dial through failover relay: %v", err)
	}
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(3 * time.Second))
	if _, err := conn.Write([]byte("taildesk")); err != nil {
		t.Fatal(err)
	}
	var reply [8]byte
	if _, err := io.ReadFull(conn, reply[:]); err != nil || string(reply[:]) != "taildesk" {
		t.Fatalf("failover relay echo = %q, %v", reply, err)
	}
}
