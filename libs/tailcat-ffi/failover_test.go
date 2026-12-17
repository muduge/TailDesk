package main

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"github.com/tailscale/tailcat"
	"tailscale.com/tailcfg"
	"tailscale.com/types/key"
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
