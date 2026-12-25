package main

import (
	"encoding/json"
	"errors"
	"sort"

	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	P "github.com/metacubex/mihomo/constant/provider"
	"github.com/metacubex/mihomo/tunnel"
)

var (
	errNoUsableGlobalExit     = errors.New("没有可用的全局出口节点")
	errSavedGlobalExitInvalid = errors.New("已保存的全局出口节点不可用")
)

// ArkTS sends the user's YAML field names in a JSON envelope. Mihomo's
// RawConfig gives the YAML "rules" field the JSON name "rule". Parse both
// spellings, preferring the source profile's canonical "rules" field.
func decodeRuntimeRawConfig(data []byte) (config.RawConfig, error) {
	// Match the native YAML loader's defaults before applying the JSON envelope.
	// A zero RawConfig also loses LAN allow prefixes and silently rejects every
	// mixed-port client, as well as selecting Global instead of Rule mode.
	raw := *config.DefaultRawConfig()
	wire := struct {
		*config.RawConfig
		YAMLRules *[]string `json:"rules"`
	}{RawConfig: &raw}
	if err := json.Unmarshal(data, &wire); err != nil {
		return config.RawConfig{}, err
	}
	if wire.YAMLRules != nil {
		raw.Rule = *wire.YAMLRules
	}
	return raw, nil
}

// Apply the app's per-profile choice after the optional global cache. Keep a
// saved manual choice pending for refreshable groups, even across DNS reloads.
func applyExplicitSelections(proxies map[string]C.Proxy, selected map[string]string) map[string]string {
	retained := make(map[string]string, len(selected))
	for group, name := range selected {
		proxy := proxies[group]
		if proxy == nil || name == "" {
			continue
		}
		adapter := proxy.Adapter()
		if selector, ok := adapter.(outboundgroup.SelectAble); ok && selector.Set(name) == nil {
			retained[group] = name
			continue
		}
		// A manual selector only uses the saved name if it becomes a member of
		// this same group. Until then, its ordinary fallback is unchanged.
		if selector, ok := adapter.(*outboundgroup.Selector); ok {
			for _, provider := range selector.Providers() {
				if vehicle := provider.VehicleType(); vehicle == P.File || vehicle == P.HTTP {
					selector.ForceSet(name)
					retained[group] = name
					break
				}
			}
		}
	}
	return retained
}

// runtimeNow is implemented by mihomo's selector, URL-test, fallback and
// load-balance groups. A real node does not implement it.
type runtimeNow interface {
	Now() string
}

// runtimeMembers is provided by GroupBase through every grouped adapter.
type runtimeMembers interface {
	GetProxies(touch bool) []C.Proxy
}

// builtInExit reports policy endpoints which do not carry traffic to a proxy.
// They remain legal for an explicit GLOBAL choice, but never count as a
// usable node when the app is deriving an exit on the user's behalf.
func builtInExit(name string) bool {
	switch name {
	case "DIRECT", "REJECT", "REJECT-DROP", "PASS", "PASS-RULE", "COMPATIBLE":
		return true
	default:
		return false
	}
}

// resolveUsableExit follows the selected group chain without touching health
// checks or delays. An untested node is still a valid route; a missing node,
// a built-in endpoint or a selector cycle is not.
func resolveUsableExit(proxies map[string]C.Proxy, name string, visited map[string]bool) (string, bool) {
	if name == "" || visited[name] {
		return "", false
	}
	proxy := proxies[name]
	if proxy == nil {
		return "", false
	}
	visited[name] = true
	if builtInExit(name) {
		return "", false
	}
	if group, ok := proxy.Adapter().(runtimeNow); ok {
		return resolveUsableExit(proxies, group.Now(), visited)
	}
	return name, true
}

// usableGlobalMember additionally requires the inherited name to be an
// actual member of GLOBAL. A selector's Now() may fall back to DIRECT when
// its saved value is stale, so checking Now() alone is not sufficient.
func usableGlobalMember(proxies map[string]C.Proxy, name string) bool {
	if name == "" {
		return false
	}
	global := proxies["GLOBAL"]
	if global == nil {
		return false
	}
	selector, ok := global.Adapter().(*outboundgroup.Selector)
	if !ok {
		return false
	}
	member := false
	for _, candidate := range selector.GetProxies(false) {
		if candidate.Name() == name {
			member = true
			break
		}
	}
	if !member {
		return false
	}
	_, usable := resolveUsableExit(proxies, name, make(map[string]bool))
	return usable
}

// primaryRuleGroup mirrors the UI's current rule group: the first
// non-GLOBAL group in the kernel's sorted JSON order which is not referenced
// by another group's member list, falling back to the first group.
func primaryRuleGroup(proxies map[string]C.Proxy) C.Proxy {
	names := make([]string, 0, len(proxies))
	for name, proxy := range proxies {
		if name == "GLOBAL" {
			continue
		}
		if _, ok := proxy.Adapter().(runtimeNow); ok {
			names = append(names, name)
		}
	}
	sort.Strings(names)
	referenced := make(map[string]bool)
	for _, name := range names {
		if members, ok := proxies[name].Adapter().(runtimeMembers); ok {
			for _, member := range members.GetProxies(false) {
				referenced[member.Name()] = true
			}
		}
	}
	for _, name := range names {
		if !referenced[name] {
			return proxies[name]
		}
	}
	if len(names) > 0 {
		return proxies[names[0]]
	}
	return nil
}

// prepareRuntimeSelections applies saved per-profile choices and, only for
// global mode without a saved GLOBAL entry, inherits the primary rule
// group's current usable node. The returned GLOBAL entry is derived state and
// is never written back to the app's profile index as a manual choice.
// Validation happens before executor.ApplyConfig, so a missing exit leaves
// the previously active mode and tunnel untouched.
func prepareRuntimeSelections(proxies map[string]C.Proxy, selected map[string]string, mode tunnel.TunnelMode) (map[string]string, error) {
	retained := applyExplicitSelections(proxies, selected)
	if mode != tunnel.Global {
		return retained, nil
	}
	if manual, ok := selected["GLOBAL"]; ok && manual != "" {
		if retained["GLOBAL"] != manual {
			return nil, errSavedGlobalExitInvalid
		}
		return retained, nil
	}
	root := primaryRuleGroup(proxies)
	if root == nil {
		return nil, errNoUsableGlobalExit
	}
	group, ok := root.Adapter().(runtimeNow)
	if !ok {
		return nil, errNoUsableGlobalExit
	}
	candidate := group.Now()
	if !usableGlobalMember(proxies, candidate) {
		return nil, errNoUsableGlobalExit
	}
	selector, ok := proxies["GLOBAL"].Adapter().(*outboundgroup.Selector)
	if !ok || selector.Set(candidate) != nil {
		return nil, errNoUsableGlobalExit
	}
	retained["GLOBAL"] = candidate
	return retained, nil
}

// Preserve the entire app-composed input on DNS changes. The base is never
// mutated, so clearing a custom DNS address restores that input's resolver.
func runtimeProfileWithDNS(base config.RawConfig, customDNS string) *config.RawConfig {
	base.Tun.Enable = true
	base.Tun.AutoRoute = false
	base.Tun.AutoDetectInterface = false
	if servers := parseDnsServers(customDNS); len(servers) > 0 {
		base.DNS.Enable = true
		base.DNS.NameServer = servers
	}
	return &base
}

// allProxiesWithProviders：合并顶层 proxies 与全部 proxy-providers 中的真实节点，
// 确保前端 /proxies 能拿到外部供应商节点的协议类型与延迟历史，且不覆盖同名代理组。
func allProxiesWithProviders(proxies map[string]C.Proxy, providers map[string]P.ProxyProvider) map[string]C.Proxy {
	merged := make(map[string]C.Proxy, len(proxies))
	for name, proxy := range proxies {
		merged[name] = proxy
	}
	for _, provider := range providers {
		if provider == nil {
			continue
		}
		for _, proxy := range provider.Proxies() {
			if proxy == nil {
				continue
			}
			name := proxy.Name()
			if _, exists := merged[name]; !exists {
				merged[name] = proxy
			}
		}
	}
	return merged
}

// lookupProxy：先按名称查顶层 proxies，再查全部 proxy-providers 中的真实节点。
// 这样对外部供应商节点测速时不会因为不在 tunnel.Proxies() 而直接返回超时。
func lookupProxy(proxies map[string]C.Proxy, providers map[string]P.ProxyProvider, name string) C.Proxy {
	if proxy := proxies[name]; proxy != nil {
		return proxy
	}
	for _, provider := range providers {
		if provider == nil {
			continue
		}
		for _, proxy := range provider.Proxies() {
			if proxy != nil && proxy.Name() == name {
				return proxy
			}
		}
	}
	return nil
}
