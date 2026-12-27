package main

import (
	"encoding/json"
	"net/netip"
	"strings"
	"testing"
)

func TestRouteHopEncodesEmptyRTTArray(t *testing.T) {
	encoded, err := json.Marshal(routeHop{Index: 3, RTTUS: []int64{}, Timeouts: 3})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(encoded), `"rtt_us":[]`) {
		t.Fatalf("empty route RTTs must remain an array: %s", encoded)
	}
}

func TestParseTraceroutePreservesHopTimeouts(t *testing.T) {
	route, err := parseTraceroute("traceroute to 1.1.1.1\n 1  192.0.2.1  1.250 ms  *  2.500 ms\n 2  1.1.1.1  10.000 ms  11.000 ms  12.000 ms\n", netip.MustParseAddr("1.1.1.1"), 4)
	if err != nil {
		t.Fatal(err)
	}
	if !route.Completed || len(route.Hops) != 2 {
		t.Fatalf("unexpected route: %#v", route)
	}
	if route.Hops[0].Address != "192.0.2.1" || len(route.Hops[0].RTTUS) != 2 || route.Hops[0].Timeouts != 1 || route.Hops[0].ResponseRate != 2.0/3.0 {
		t.Fatalf("unexpected first hop: %#v", route.Hops[0])
	}
	if route.Hops[0].RTTUS == nil || route.Hops[1].RTTUS == nil {
		t.Fatal("route hop RTT samples must encode as arrays, including empty arrays")
	}
}

func TestTracerouteUsesBoundedTCPProbeParameters(t *testing.T) {
	cfg := probeConfig{Source: netip.MustParseAddr("8.8.8.8"), Interface: "eth0"}
	command := tracerouteArgs(cfg, netip.MustParseAddr("1.1.1.1"), 50000, 443)
	joined := strings.Join(command, " ")
	for _, expected := range []string{"-T", "-m 24", "-q 3", "-p 443", "--sport=50000", "-s 8.8.8.8", "-i eth0"} {
		if !strings.Contains(joined, expected) {
			t.Fatalf("traceroute args missing %q: %s", expected, joined)
		}
	}
}

func TestParseTracerouteRejectsEmptyOutput(t *testing.T) {
	if _, err := parseTraceroute("", netip.MustParseAddr("1.1.1.1"), 4); err == nil {
		t.Fatal("empty traceroute unexpectedly succeeded")
	}
}
