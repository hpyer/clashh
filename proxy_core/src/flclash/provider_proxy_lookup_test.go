package main

import (
	"testing"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/adapter/outbound"
	C "github.com/metacubex/mihomo/constant"
	P "github.com/metacubex/mihomo/constant/provider"
)

type stubProxyProvider struct {
	P.ProxyProvider
	name    string
	proxies []C.Proxy
}

func (s *stubProxyProvider) Name() string       { return s.name }
func (s *stubProxyProvider) Proxies() []C.Proxy { return s.proxies }

func TestLookupAndMergeProviderProxies(t *testing.T) {
	topDirect := adapter.NewProxy(outbound.NewDirect())
	providerNode := adapter.NewProxy(outbound.NewReject())
	// 用带不同名称的适配器验证 provider 节点不会覆盖顶层同名项，且独有节点能被查到并合并。
	namedTop := map[string]C.Proxy{
		"DIRECT": topDirect,
	}
	providers := map[string]P.ProxyProvider{
		"sub": &stubProxyProvider{
			name:    "sub",
			proxies: []C.Proxy{providerNode},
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
