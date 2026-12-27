//go:build linux

package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/netip"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
)

type pathIdentity struct {
	SourcePublicIP      string `json:"source_public_ip"`
	DestinationPublicIP string `json:"destination_public_ip"`
	SourceInterface     string `json:"source_interface"`
	RouteTable          uint32 `json:"route_table"`
	AddressFamily       int    `json:"address_family"`
	PathValidation      string `json:"path_validation"`
}

type pathGuard struct {
	source netip.Addr
	iface  string
	run    func(context.Context, ...string) ([]byte, error)
}

var physicalProviderLinkFn = physicalProviderLink

func publicIP(addr netip.Addr) bool {
	if !addr.IsValid() || addr.Is4In6() || !addr.IsGlobalUnicast() || addr.IsPrivate() || addr.IsLoopback() || addr.IsLinkLocalUnicast() || addr.IsMulticast() || addr.IsUnspecified() {
		return false
	}
	var reserved []netip.Prefix
	if addr.Is4() {
		reserved = []netip.Prefix{
			netip.MustParsePrefix("0.0.0.0/8"), netip.MustParsePrefix("100.64.0.0/10"),
			netip.MustParsePrefix("192.0.0.0/24"), netip.MustParsePrefix("192.0.2.0/24"),
			netip.MustParsePrefix("192.88.99.0/24"), netip.MustParsePrefix("198.18.0.0/15"),
			netip.MustParsePrefix("198.51.100.0/24"), netip.MustParsePrefix("203.0.113.0/24"),
			netip.MustParsePrefix("224.0.0.0/4"), netip.MustParsePrefix("240.0.0.0/4"),
		}
	} else {
		reserved = []netip.Prefix{
			netip.MustParsePrefix("::/128"), netip.MustParsePrefix("::1/128"),
			netip.MustParsePrefix("::ffff:0:0/96"), netip.MustParsePrefix("64:ff9b:1::/48"),
			netip.MustParsePrefix("100::/64"), netip.MustParsePrefix("2001::/23"),
			netip.MustParsePrefix("2001:db8::/32"), netip.MustParsePrefix("2002::/16"),
			netip.MustParsePrefix("3fff::/20"), netip.MustParsePrefix("ff00::/8"),
		}
	}
	for _, prefix := range reserved {
		if prefix.Contains(addr) {
			return false
		}
	}
	return true
}

func (g pathGuard) verify(ctx context.Context, dst netip.Addr, sport, dport uint16) (pathIdentity, error) {
	if !publicIP(g.source) || !publicIP(dst) || g.iface == "" || dport == 0 {
		return pathIdentity{}, errors.New("non_public_path: invalid public endpoint or interface")
	}
	if err := physicalProviderLinkFn(g.iface); err != nil {
		return pathIdentity{}, fmt.Errorf("non_public_path: %w", err)
	}
	run := g.run
	if run == nil {
		run = func(ctx context.Context, args ...string) ([]byte, error) {
			return exec.CommandContext(ctx, "ip", args...).Output()
		}
	}
	family := "-4"
	addressFamily := 4
	if g.source.Is6() != dst.Is6() {
		return pathIdentity{}, errors.New("non_public_path: address family mismatch")
	}
	if dst.Is6() {
		family, addressFamily = "-6", 6
	}
	args := []string{"-N", "-d", "-j", family, "route", "get", dst.String(), "from", g.source.String(), "uid", strconv.Itoa(os.Getuid()), "ipproto", "tcp"}
	if sport != 0 {
		args = append(args, "sport", strconv.Itoa(int(sport)))
	}
	args = append(args, "dport", strconv.Itoa(int(dport)))
	routeBytes, err := run(ctx, args...)
	if err != nil {
		return pathIdentity{}, fmt.Errorf("route lookup: %w", err)
	}
	iface, table, prefsrc, err := parseRoute(routeBytes)
	if err != nil || iface != g.iface || !prefsrc.IsValid() || prefsrc != g.source {
		return pathIdentity{}, errors.New("non_public_path: route is missing or inconsistent")
	}
	if table == 0 || table == 255 {
		return pathIdentity{}, fmt.Errorf("non_public_path: unsupported route table %d", table)
	}
	addrBytes, err := run(ctx, "-j", family, "addr", "show", "dev", g.iface)
	if err != nil || !interfaceHasAddress(addrBytes, g.source) {
		return pathIdentity{}, errors.New("non_public_path: source is not assigned to selected interface")
	}
	return pathIdentity{g.source.String(), dst.String(), iface, table, addressFamily, "public"}, nil
}

func (g pathGuard) control(network, address string, c syscall.RawConn) error {
	if network != "tcp" && network != "tcp4" && network != "tcp6" {
		return fmt.Errorf("unsupported network %q", network)
	}
	if g.iface == "" {
		return errors.New("missing source interface")
	}
	var socketErr error
	if err := c.Control(func(fd uintptr) {
		socketErr = syscall.SetsockoptString(int(fd), syscall.SOL_SOCKET, 25, g.iface)
	}); err != nil {
		return err
	}
	return socketErr
}

type routeResult struct {
	Type      json.RawMessage `json:"type"`
	Dev       string          `json:"dev"`
	Table     json.RawMessage `json:"table"`
	From      string          `json:"from"`
	Prefsrc   string          `json:"prefsrc"`
	Nexthops  json.RawMessage `json:"nexthops"`
	Multipath json.RawMessage `json:"multipath"`
	Encap     json.RawMessage `json:"encap"`
	NHID      json.RawMessage `json:"nhid"`
}

func parseRoute(data []byte) (string, uint32, netip.Addr, error) {
	var routes []routeResult
	if err := json.Unmarshal(data, &routes); err != nil || len(routes) != 1 {
		return "", 0, netip.Addr{}, errors.New("route result is not a single JSON route")
	}
	r := routes[0]
	if r.Dev == "" || len(r.Type) == 0 || !validUnicastType(r.Type) || nonEmptyJSON(r.Nexthops) || nonEmptyJSON(r.Multipath) || nonEmptyJSON(r.Encap) || nonEmptyJSON(r.NHID) {
		return "", 0, netip.Addr{}, errors.New("route type or nexthop is ambiguous")
	}
	if len(r.Table) == 0 {
		return "", 0, netip.Addr{}, errors.New("route table is missing")
	}
	table, err := numericJSON(r.Table)
	if err != nil {
		return "", 0, netip.Addr{}, errors.New("route table is not numeric")
	}
	prefsrc := r.Prefsrc
	if prefsrc == "" {
		prefsrc = r.From
	}
	if prefsrc == "" {
		return "", 0, netip.Addr{}, errors.New("route source is missing")
	}
	var source netip.Addr
	if prefsrc != "" {
		var err error
		source, err = netip.ParseAddr(prefsrc)
		if err != nil {
			return "", 0, netip.Addr{}, errors.New("invalid route source")
		}
	}
	return r.Dev, table, source, nil
}

func validUnicastType(raw json.RawMessage) bool {
	var text string
	if json.Unmarshal(raw, &text) == nil {
		return text == "unicast" || text == "1"
	}
	var number int
	return json.Unmarshal(raw, &number) == nil && number == 1
}

func numericJSON(raw json.RawMessage) (uint32, error) {
	var number uint32
	if json.Unmarshal(raw, &number) == nil {
		return number, nil
	}
	var text string
	if json.Unmarshal(raw, &text) != nil || text == "" {
		return 0, errors.New("not numeric")
	}
	number64, err := strconv.ParseUint(text, 10, 32)
	return uint32(number64), err
}

func nonEmptyJSON(raw json.RawMessage) bool {
	if len(raw) == 0 {
		return false
	}
	if string(raw) == "null" {
		return false
	}
	var values []json.RawMessage
	if json.Unmarshal(raw, &values) == nil {
		return len(values) != 0
	}
	return true
}

func interfaceHasAddress(data []byte, source netip.Addr) bool {
	var links []struct {
		AddrInfo []struct {
			Local string `json:"local"`
		} `json:"addr_info"`
	}
	if json.Unmarshal(data, &links) != nil {
		return false
	}
	for _, link := range links {
		for _, info := range link.AddrInfo {
			if addr, err := netip.ParseAddr(info.Local); err == nil && addr == source {
				return true
			}
		}
	}
	return false
}

func physicalProviderLink(iface string) error {
	base := filepath.Join("/sys/class/net", iface)
	if _, err := os.Stat(filepath.Join(base, "device")); err != nil {
		return errors.New("interface is not a direct physical device")
	}
	if _, err := os.Stat(filepath.Join(base, "master")); err == nil {
		return errors.New("interface is enslaved to a bridge or VRF")
	}
	kind, err := os.ReadFile(filepath.Join(base, "type"))
	if err != nil || strings.TrimSpace(string(kind)) != "1" {
		return errors.New("interface is not ethernet")
	}
	idx, err1 := os.ReadFile(filepath.Join(base, "ifindex"))
	link, err2 := os.ReadFile(filepath.Join(base, "iflink"))
	if err1 != nil || err2 != nil || strings.TrimSpace(string(idx)) != strings.TrimSpace(string(link)) {
		return errors.New("interface is not a direct NIC")
	}
	return nil
}
