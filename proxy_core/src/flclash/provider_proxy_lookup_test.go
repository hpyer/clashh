package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"github.com/metacubex/mihomo/config"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/adapter/outbound"
	"github.com/metacubex/mihomo/adapter/outboundgroup"
	C "github.com/metacubex/mihomo/constant"
	P "github.com/metacubex/mihomo/constant/provider"
)

type stubProxyProvider struct {
	P.ProxyProvider
	name        string
	proxies     []C.Proxy
	vehicleType P.VehicleType
	rawJSON     string
	updateErr   error
	updated     int
}

func (s *stubProxyProvider) Version() uint32            { return 1 }
func (s *stubProxyProvider) Name() string               { return s.name }
func (s *stubProxyProvider) Proxies() []C.Proxy         { return s.proxies }
func (s *stubProxyProvider) Type() P.ProviderType       { return P.Proxy }
func (s *stubProxyProvider) VehicleType() P.VehicleType { return s.vehicleType }
func (s *stubProxyProvider) Update() error {
	s.updated++
	return s.updateErr
}
func (s *stubProxyProvider) MarshalJSON() ([]byte, error) {
	if s.rawJSON == "" {
		return []byte(`{}`), nil
	}
	return []byte(s.rawJSON), nil
}

func TestLookupAndMergeProviderProxies(t *testing.T) {
	topDirect := adapter.NewProxy(outbound.NewDirect())
	providerNode := adapter.NewProxy(outbound.NewReject())
	// 验证 provider 节点不会覆盖顶层同名项，且独有节点能被查到并合并。
	namedTop := map[string]C.Proxy{
		"DIRECT": topDirect,
	}
	providers := map[string]P.ProxyProvider{
		"sub": &stubProxyProvider{
			name:        "sub",
			vehicleType: P.HTTP,
			proxies:     []C.Proxy{providerNode},
		},
	}

	if got := lookupProxy(namedTop, providers, "REJECT"); got != providerNode {
		t.Fatalf("lookupProxy(REJECT) = %v, want provider node", got)
	}
	if got := lookupProxy(namedTop, providers, "DIRECT"); got != topDirect {
		t.Fatalf("lookupProxy(DIRECT) = %v, want top-level proxy", got)
	}
	if got := lookupProxy(namedTop, providers, "MISSING"); got != nil {
		t.Fatalf("lookupProxy(MISSING) = %v, want nil", got)
	}

	merged := allProxiesWithProviders(namedTop, providers)
	if merged["DIRECT"] != topDirect {
		t.Fatalf("merged[DIRECT] was unexpectedly replaced")
	}
	if merged["REJECT"] != providerNode {
		t.Fatalf("merged[REJECT] missing provider node")
	}
}

func TestCollectExternalProvidersFiltersCompatibleAndExtractsMeta(t *testing.T) {
	node := adapter.NewProxy(outbound.NewDirect())
	providers := map[string]P.ProxyProvider{
		"default": &stubProxyProvider{
			name:        "default",
			vehicleType: P.Compatible,
			proxies:     []C.Proxy{node},
		},
		"beta": &stubProxyProvider{
			name:        "beta",
			vehicleType: P.File,
			proxies:     []C.Proxy{node},
			rawJSON:     `{"updatedAt":"2026-12-28T08:00:00Z"}`,
		},
		"alpha": &stubProxyProvider{
			name:        "alpha",
			vehicleType: P.HTTP,
			proxies:     []C.Proxy{node},
			rawJSON:     `{"updatedAt":"2026-12-28T09:30:00Z","subscriptionInfo":{"Upload":1024,"Download":2048,"Total":10240,"Expire":1800000000}}`,
		},
	}

	got := collectExternalProviders(providers)
	if len(got) != 2 {
		t.Fatalf("len(collectExternalProviders) = %d, want 2", len(got))
	}
	if got[0].Name != "alpha" || got[1].Name != "beta" {
		t.Fatalf("providers not sorted by name: %q, %q", got[0].Name, got[1].Name)
	}
	if got[0].VehicleType != "HTTP" || got[0].UpdatedAt != "2026-12-28T09:30:00Z" {
		t.Fatalf("unexpected alpha meta: %+v", got[0])
	}
	if got[0].SubscriptionInfo == nil ||
		got[0].SubscriptionInfo.Upload != 1024 ||
		got[0].SubscriptionInfo.Download != 2048 ||
		got[0].SubscriptionInfo.Total != 10240 ||
		got[0].SubscriptionInfo.Expire != 1800000000 {
		t.Fatalf("unexpected alpha subscriptionInfo: %+v", got[0].SubscriptionInfo)
	}
	if got[1].VehicleType != "File" || got[1].SubscriptionInfo != nil {
		t.Fatalf("unexpected beta meta: %+v", got[1])
	}

	raw, err := json.Marshal(got)
	if err != nil || !strings.Contains(string(raw), `"subscriptionInfo"`) {
		t.Fatalf("marshal failed or missing subscriptionInfo: %s, err=%v", string(raw), err)
	}
}

func TestUpdateExternalProviderAndErrorSanitization(t *testing.T) {
	okProvider := &stubProxyProvider{
		name:        "airport",
		vehicleType: P.HTTP,
	}
	failProvider := &stubProxyProvider{
		name:        "broken",
		vehicleType: P.HTTP,
		updateErr:   errors.New(`Get "https://secret.example.com/sub?token=abc123": dial tcp: i/o timeout`),
	}
	builtin := &stubProxyProvider{
		name:        "default",
		vehicleType: P.Compatible,
	}
	providers := map[string]P.ProxyProvider{
		"airport": okProvider,
		"broken":  failProvider,
		"default": builtin,
	}

	if msg := refreshExternalProvider(providers, "airport"); msg != "" {
		t.Fatalf("refreshExternalProvider(airport) = %q, want empty", msg)
	}
	if okProvider.updated != 1 {
		t.Fatalf("okProvider.updated = %d, want 1", okProvider.updated)
	}
	if msg := refreshExternalProvider(providers, "default"); msg != "provider not found" {
		t.Fatalf("refreshExternalProvider(default) = %q, want provider not found", msg)
	}
	if msg := refreshExternalProvider(providers, ""); msg != "provider name required" {
		t.Fatalf("refreshExternalProvider(empty) = %q, want provider name required", msg)
	}
	errMsg := refreshExternalProvider(providers, "broken")
	if strings.Contains(errMsg, "secret.example.com") || strings.Contains(errMsg, "abc123") {
		t.Fatalf("refreshExternalProvider leaked secret URL: %q", errMsg)
	}
	if !strings.Contains(errMsg, "<redacted-url>") || !strings.Contains(errMsg, "i/o timeout") {
		t.Fatalf("unexpected sanitized error: %q", errMsg)
	}
}

func TestDuplicateNodeNameAcrossProvidersIsDeterministic(t *testing.T) {
	nodeA := adapter.NewProxy(outbound.NewReject())
	nodeB := adapter.NewProxy(outbound.NewReject())
	if nodeA == nodeB {
		t.Fatalf("expected distinct proxy instances")
	}
	providers := map[string]P.ProxyProvider{
		"provider-b": &stubProxyProvider{
			name:        "provider-b",
			vehicleType: P.File,
			proxies:     []C.Proxy{nodeB},
		},
		"provider-a": &stubProxyProvider{
			name:        "provider-a",
			vehicleType: P.File,
			proxies:     []C.Proxy{nodeA},
		},
	}

	for i := 0; i < 1000; i++ {
		merged := allProxiesWithProviders(map[string]C.Proxy{}, providers)
		lookedUp := lookupProxy(map[string]C.Proxy{}, providers, "REJECT")
		if merged["REJECT"] != nodeA {
			t.Fatalf("iter %d: allProxiesWithProviders selected wrong endpoint", i)
		}
		if lookedUp != merged["REJECT"] {
			t.Fatalf("iter %d: lookupProxy endpoint diverged from allProxiesWithProviders", i)
		}
	}
}

func mustSocksProxy(t *testing.T, name string, port int) C.Proxy {
	t.Helper()
	s, err := outbound.NewSocks5(outbound.Socks5Option{
		Name:   name,
		Server: "127.0.0.1",
		Port:   port,
	})
	if err != nil {
		t.Fatalf("NewSocks5(%s:%d) failed: %v", name, port, err)
	}
	return adapter.NewProxy(s)
}

func TestLookupProxyForGroupDisambiguatesDuplicateProviderNodes(t *testing.T) {
	sharedA := mustSocksProxy(t, "shared", 21001)
	sharedB := mustSocksProxy(t, "shared", 21002)
	uniqueB := mustSocksProxy(t, "only-b", 21003)

	provA := &stubProxyProvider{
		name:        "provider-a",
		vehicleType: P.File,
		proxies:     []C.Proxy{sharedA},
	}
	provB := &stubProxyProvider{
		name:        "provider-b",
		vehicleType: P.File,
		proxies:     []C.Proxy{sharedB, uniqueB},
	}

	selA, err := outboundgroup.NewSelector(
		outboundgroup.GroupCommonOption{Name: "GroupA"},
		outboundgroup.SelectorOption{},
		nil,
		[]P.ProxyProvider{provA},
	)
	if err != nil {
		t.Fatalf("NewSelector(GroupA) failed: %v", err)
	}
	selB, err := outboundgroup.NewSelector(
		outboundgroup.GroupCommonOption{Name: "GroupB"},
		outboundgroup.SelectorOption{},
		nil,
		[]P.ProxyProvider{provB},
	)
	if err != nil {
		t.Fatalf("NewSelector(GroupB) failed: %v", err)
	}
	groupA := adapter.NewProxy(selA)
	groupB := adapter.NewProxy(selB)
	topDirect := adapter.NewProxy(outbound.NewDirect())

	proxies := map[string]C.Proxy{
		"GroupA": groupA,
		"GroupB": groupB,
		"DIRECT": topDirect,
	}
	providers := map[string]P.ProxyProvider{
		"provider-a": provA,
		"provider-b": provB,
	}

	for i := 0; i < 200; i++ {
		gotA, reasonA := lookupProxyForGroup(proxies, providers, "GroupA", "shared")
		if reasonA != "" || gotA == nil || gotA.Addr() != "127.0.0.1:21001" {
			t.Fatalf("iter %d: GroupA/shared = (%v, %q), want 127.0.0.1:21001", i, gotA, reasonA)
		}
		gotB, reasonB := lookupProxyForGroup(proxies, providers, "GroupB", "shared")
		if reasonB != "" || gotB == nil || gotB.Addr() != "127.0.0.1:21002" {
			t.Fatalf("iter %d: GroupB/shared = (%v, %q), want 127.0.0.1:21002", i, gotB, reasonB)
		}
	}

	// 未指定代理组时，同名外部节点存在多个不同端点应明确返回 ambiguous，而不是误测另一端点。
	if got, reason := lookupProxyForGroup(proxies, providers, "", "shared"); got != nil || reason != "ambiguous" {
		t.Fatalf("unscoped duplicate node = (%v, %q), want (nil, ambiguous)", got, reason)
	}

	// 唯一外部节点不传代理组仍保持兼容命中。
	if got, reason := lookupProxyForGroup(proxies, providers, "", "only-b"); reason != "" || got == nil || got.Addr() != "127.0.0.1:21003" {
		t.Fatalf("unscoped unique node = (%v, %q), want 127.0.0.1:21003", got, reason)
	}

	// 顶层节点独立查询；非成员不能越过组边界。
	if got, reason := lookupProxyForGroup(proxies, providers, "GroupA", "DIRECT"); got != nil || reason != "missing" {
		t.Fatalf("GroupA/DIRECT not a member: (%v, %q)", got, reason)
	}

	if got, reason := lookupProxyForGroup(proxies, providers, "", "DIRECT"); reason != "" || got != topDirect {
		t.Fatalf("DIRECT = (%v, %q), want DIRECT", got, reason)
	}
	if got, reason := lookupProxyForGroup(proxies, providers, "GroupA", "MISSING"); got != nil || reason != "missing" {
		t.Fatalf("GroupA/MISSING = (%v, %q), want (nil, missing)", got, reason)
	}
}

func TestLookupUsesEffectiveFilteredGroup(t *testing.T) {
	home := t.TempDir()
	old := C.Path.HomeDir()
	C.SetHomeDir(home)
	defer C.SetHomeDir(old)
	for i, typ := range []string{"socks5", "http"} {
		data := fmt.Sprintf("proxies:\n- {name: shared, type: %s, server: 127.0.0.1, port: %d}\n", typ, 21001+i)
		if err := os.WriteFile(filepath.Join(home, fmt.Sprintf("p%d.yaml", i)), []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
	}
	raw := []byte("mode: rule\nproxy-providers:\n  a: {type: file, path: p0.yaml}\n  b: {type: file, path: p1.yaml}\nproxy-groups:\n- {name: Filtered, type: select, use: [a,b], exclude-type: HTTP}\nrules: ['MATCH,Filtered']\n")
	cfg, err := config.Parse(raw)
	if err != nil {
		t.Fatal(err)
	}
	for _, pr := range cfg.Providers {
		if err := pr.Initial(); err != nil {
			t.Fatal(err)
		}
		if c, ok := pr.(interface{ Close() error }); ok {
			defer c.Close()
		}
	}
	sel := cfg.Proxies["Filtered"].Adapter().(*outboundgroup.Selector)
	members := sel.GetProxies(false)
	if len(members) != 1 {
		t.Fatalf("fixture not filtered: %v", members)
	}
	if err := sel.Set("shared"); err != nil {
		t.Fatal(err)
	}
	actual := sel.Unwrap(nil, false).Addr()
	got, reason := lookupProxyForGroup(cfg.Proxies, cfg.Providers, "Filtered", "shared")
	t.Logf("actual filtered group members=%d, selected=%s; lookup=%v, reason=%s", len(members), actual, got, reason)
	if got == nil || actual != got.Addr() {
		t.Errorf("valid visible node in filtered group does not resolve to actual selected endpoint")
	}
}

func TestProxyIdentitySnapshotOnlyActualCollisions(t *testing.T) {
	a := mustSocksProxy(t, "shared", 21001)
	b := mustSocksProxy(t, "shared", 21002)
	single := mustSocksProxy(t, "single", 21003)
	pa := &stubProxyProvider{name: "a", vehicleType: P.File, proxies: []C.Proxy{a, single}}
	pb := &stubProxyProvider{name: "b", vehicleType: P.File, proxies: []C.Proxy{b, single}}
	makeGroup := func(name string, p P.ProxyProvider) C.Proxy {
		g, err := outboundgroup.NewSelector(outboundgroup.GroupCommonOption{Name: name}, outboundgroup.SelectorOption{}, nil, []P.ProxyProvider{p})
		if err != nil {
			t.Fatal(err)
		}
		return adapter.NewProxy(g)
	}
	proxies := map[string]C.Proxy{"A": makeGroup("A", pa), "B": makeGroup("B", pb), "single": single}
	names, scoped := proxyIdentitySnapshot(proxies, map[string]P.ProxyProvider{"a": pa, "b": pb})
	if len(names) != 1 || names[0] != "shared" || scoped["A"]["shared"] != a || scoped["B"]["shared"] != b || scoped["A"]["single"] != nil {
		t.Fatalf("incorrect collision scope: %v %v", names, scoped)
	}
	if p, why := lookupProxyForGroup(proxies, map[string]P.ProxyProvider{"a": pa, "b": pb}, "", "single"); p != single || why != "" {
		t.Fatalf("single repeated reference got %v %q", p, why)
	}
	// Top-level and supplier nodes with different identities must not silently alias.
	proxies["shared"] = a
	if p, why := lookupProxyForGroup(proxies, map[string]P.ProxyProvider{"b": pb}, "", "shared"); p != nil || why != "ambiguous" {
		t.Fatalf("top/provider collision %v %q", p, why)
	}
}
