//go:build linux

package main

import (
	"context"
	"fmt"
	"net/netip"
	"os"
	"reflect"
	"strings"
	"testing"
)

func TestPublicIP(t *testing.T) {
	tests := []struct {
		name string
		addr string
		want bool
	}{
		{name: "ipv4 public", addr: "8.8.8.8", want: true},
		{name: "ipv6 public", addr: "2001:4860:4860::8888", want: true},
		{name: "private ipv4", addr: "10.0.0.1"},
		{name: "carrier grade nat", addr: "100.64.0.1"},
		{name: "documentation ipv4", addr: "192.0.2.1"},
		{name: "benchmark ipv4", addr: "198.18.0.1"},
		{name: "link local ipv4", addr: "169.254.1.1"},
		{name: "loopback ipv4", addr: "127.0.0.1"},
		{name: "private ipv6", addr: "fd00::1"},
		{name: "documentation ipv6", addr: "2001:db8::1"},
		{name: "teredo ipv6", addr: "2001:0::1"},
		{name: "mapped ipv4", addr: "::ffff:8.8.8.8"},
		{name: "multicast ipv6", addr: "ff02::1"},
		{name: "invalid", addr: "not-an-address"},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			addr, err := netip.ParseAddr(test.addr)
			if test.addr != "not-an-address" && err != nil {
				t.Fatal(err)
			}
			if got := publicIP(addr); got != test.want {
				t.Fatalf("publicIP(%q) = %v, want %v", test.addr, got, test.want)
			}
		})
	}
}

func TestParseRoute(t *testing.T) {
	tests := []struct {
		name string
		data string
		want string
		ok   bool
	}{
		{
			name: "numeric output and prefsrc",
			data: `[{"type":"1","dev":"wan0","table":"254","prefsrc":"8.8.8.8"}]`,
			want: "8.8.8.8",
			ok:   true,
		},
		{
			name: "from source fallback",
			data: `[{"type":"unicast","dev":"wan0","table":254,"from":"8.8.8.8"}]`,
			want: "8.8.8.8",
			ok:   true,
		},
		{
			name: "empty nexthops is not multipath",
			data: `[{"type":1,"dev":"wan0","table":"254","from":"8.8.8.8","nexthops":[]}]`,
			want: "8.8.8.8",
			ok:   true,
		},
		{
			name: "missing table",
			data: `[{"type":"1","dev":"wan0","from":"8.8.8.8"}]`,
		},
		{
			name: "named table",
			data: `[{"type":"1","dev":"wan0","table":"main","from":"8.8.8.8"}]`,
		},
		{
			name: "wrong table",
			data: `[{"type":"1","dev":"wan0","table":"100","from":"8.8.8.8"}]`,
			want: "8.8.8.8",
			ok:   true,
		},
		{
			name: "local route",
			data: `[{"type":"local","dev":"wan0","table":"254","from":"8.8.8.8"}]`,
		},
		{
			name: "multipath route",
			data: `[{"type":"1","dev":"wan0","table":"254","from":"8.8.8.8","nexthops":[{"dev":"wan0"}]}]`,
		},
		{
			name: "missing device",
			data: `[{"type":"1","table":"254","from":"8.8.8.8"}]`,
		},
		{
			name: "invalid source",
			data: `[{"type":"1","dev":"wan0","table":"254","from":"bogus"}]`,
		},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			iface, table, source, err := parseRoute([]byte(test.data))
			if !test.ok {
				if err == nil {
					t.Fatalf("parseRoute() unexpectedly succeeded: iface=%q table=%d source=%s", iface, table, source)
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			if iface != "wan0" || table == 0 || source.String() != test.want {
				t.Fatalf("parseRoute() = iface=%q table=%d source=%s", iface, table, source)
			}
		})
	}
}

func TestPathGuardVerify(t *testing.T) {
	oldLinkCheck := physicalProviderLinkFn
	physicalProviderLinkFn = func(string) error { return nil }
	t.Cleanup(func() { physicalProviderLinkFn = oldLinkCheck })

	source := netip.MustParseAddr("8.8.8.8")
	destination := netip.MustParseAddr("1.1.1.1")
	var calls [][]string
	run := func(_ context.Context, args ...string) ([]byte, error) {
		calls = append(calls, append([]string(nil), args...))
		if len(args) > 4 && args[4] == "route" {
			return []byte(`[{"type":"1","dev":"wan0","table":"254","from":"8.8.8.8"}]`), nil
		}
		return []byte(`[{"ifname":"wan0","addr_info":[{"local":"8.8.8.8"}]}]`), nil
	}

	guard := pathGuard{source: source, iface: "wan0", run: run}
	identity, err := guard.verify(context.Background(), destination, 0, 443)
	if err != nil {
		t.Fatal(err)
	}
	wantIdentity := pathIdentity{
		SourcePublicIP:      "8.8.8.8",
		DestinationPublicIP: "1.1.1.1",
		SourceInterface:     "wan0",
		RouteTable:          254,
		AddressFamily:       4,
		PathValidation:      "public",
	}
	if !reflect.DeepEqual(identity, wantIdentity) {
		t.Fatalf("verify() identity = %#v, want %#v", identity, wantIdentity)
	}
	wantRouteArgs := []string{"-N", "-d", "-j", "-4", "route", "get", "1.1.1.1", "from", "8.8.8.8", "uid", fmt.Sprint(os.Getuid()), "ipproto", "tcp", "dport", "443"}
	wantAddrArgs := []string{"-j", "-4", "addr", "show", "dev", "wan0"}
	if !reflect.DeepEqual(calls, [][]string{wantRouteArgs, wantAddrArgs}) {
		t.Fatalf("ip calls = %#v, want %#v", calls, [][]string{wantRouteArgs, wantAddrArgs})
	}

	calls = nil
	if _, err := guard.verify(context.Background(), destination, 40000, 443); err != nil {
		t.Fatal(err)
	}
	if len(calls) == 0 || !strings.Contains(strings.Join(calls[0], " "), "sport 40000") {
		t.Fatalf("sport was not included in route diagnostic: %#v", calls)
	}
}

func TestPathGuardAcceptsVerifiedCustomPublicTable(t *testing.T) {
	oldLinkCheck := physicalProviderLinkFn
	physicalProviderLinkFn = func(string) error { return nil }
	t.Cleanup(func() { physicalProviderLinkFn = oldLinkCheck })
	guard := pathGuard{
		source: netip.MustParseAddr("8.8.8.8"),
		iface:  "wan0",
		run: func(_ context.Context, args ...string) ([]byte, error) {
			if len(args) > 4 && args[4] == "route" {
				return []byte(`[{"type":"1","dev":"wan0","table":"100","from":"8.8.8.8"}]`), nil
			}
			return []byte(`[{"ifname":"wan0","addr_info":[{"local":"8.8.8.8"}]}]`), nil
		},
	}
	identity, err := guard.verify(context.Background(), netip.MustParseAddr("1.1.1.1"), 0, 443)
	if err != nil || identity.RouteTable != 100 {
		t.Fatalf("custom public table verify = %#v, %v", identity, err)
	}
}

func TestPathGuardVerifyRejectsInvalidChoices(t *testing.T) {
	oldLinkCheck := physicalProviderLinkFn
	physicalProviderLinkFn = func(string) error { return nil }
	t.Cleanup(func() { physicalProviderLinkFn = oldLinkCheck })

	guard := pathGuard{
		source: netip.MustParseAddr("10.0.0.2"),
		iface:  "wan0",
		run: func(context.Context, ...string) ([]byte, error) {
			t.Fatal("route command should not run for a private source")
			return nil, nil
		},
	}
	if _, err := guard.verify(context.Background(), netip.MustParseAddr("1.1.1.1"), 0, 443); err == nil || !strings.Contains(err.Error(), "non_public_path") {
		t.Fatalf("private source verify error = %v", err)
	}

	guard.source = netip.MustParseAddr("8.8.8.8")
	if _, err := guard.verify(context.Background(), netip.MustParseAddr("192.0.2.1"), 0, 443); err == nil || !strings.Contains(err.Error(), "non_public_path") {
		t.Fatalf("documentation destination verify error = %v", err)
	}
	if _, err := guard.verify(context.Background(), netip.MustParseAddr("1.1.1.1"), 0, 0); err == nil || !strings.Contains(err.Error(), "non_public_path") {
		t.Fatalf("zero destination port verify error = %v", err)
	}
}
