package main

import (
	"context"
	"crypto/ed25519"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"fmt"
	"net/netip"
	"os/exec"
	"strconv"
	"strings"
	"time"

	"github.com/gorilla/websocket"
)

const (
	tracerouteMaxHops = 24
	tracerouteQueries = 3
	maxRouteOutput    = 12 * 1024
)

func measureRoute(ctx context.Context, control *websocket.Conn, controlCert tls.Certificate, serverKey ed25519.PublicKey,
	cfg probeConfig, guard pathGuard, j job, serverLeaf, ca *x509.Certificate) error {
	port := uint16(portMin + uint16(j.ID%int64(portMax-portMin+1)))
	sport := randomSourcePort(j.ID, 0)
	identity, err := guard.verify(ctx, j.Destination.IP, sport, port)
	if err != nil {
		return sendResult(control, controlCert, serverKey, j, measurement{Status: "non_public_path"})
	}
	started := time.Now()
	snapshot, err := runTraceroute(ctx, cfg, j.Destination.IP, sport, port)
	if err != nil {
		return sendResult(control, controlCert, serverKey, j, measurement{Status: "unavailable"})
	}
	snapshot.Path = identity
	return sendResult(control, controlCert, serverKey, j, measurement{
		Status:     "measured",
		DurationMS: time.Since(started).Milliseconds(),
		Route:      &snapshot,
	})
}

func runTraceroute(parent context.Context, cfg probeConfig, target netip.Addr, sport, port uint16) (routeSnapshot, error) {
	ctx, cancel := context.WithTimeout(parent, 35*time.Second)
	defer cancel()
	addressFamily := 4
	if target.Is6() {
		addressFamily = 6
	}
	args := tracerouteArgs(cfg, target, sport, port)
	cmd := exec.CommandContext(ctx, "traceroute", args...)
	output, err := cmd.CombinedOutput()
	if len(output) > maxRouteOutput {
		return routeSnapshot{}, errors.New("traceroute output exceeded limit")
	}
	snapshot, parseErr := parseTraceroute(string(output), target, addressFamily)
	if parseErr != nil {
		return routeSnapshot{}, parseErr
	}
	if err != nil && len(snapshot.Hops) == 0 {
		return routeSnapshot{}, fmt.Errorf("traceroute failed: %w", err)
	}
	return snapshot, nil
}

func tracerouteArgs(cfg probeConfig, target netip.Addr, sport, port uint16) []string {
	family := "-4"
	if target.Is6() {
		family = "-6"
	}
	return []string{
		family,
		"-n",
		"-T",
		"-q", strconv.Itoa(tracerouteQueries),
		"-w", "1",
		"-m", strconv.Itoa(tracerouteMaxHops),
		"-p", strconv.Itoa(int(port)),
		"--sport=" + strconv.Itoa(int(sport)),
		"-s", cfg.Source.String(),
		"-i", cfg.Interface,
		target.String(),
	}
}

func parseTraceroute(raw string, target netip.Addr, family int) (routeSnapshot, error) {
	lines := strings.Split(raw, "\n")
	snapshot := routeSnapshot{Tool: "traceroute", Target: target.String(), AddressFamily: family, Raw: raw}
	if len(raw) > maxRouteOutput {
		return snapshot, errors.New("traceroute output exceeded limit")
	}
	for _, line := range lines {
		fields := strings.Fields(line)
		if len(fields) < 2 {
			continue
		}
		index, err := strconv.Atoi(fields[0])
		if err != nil || index < 1 || index > tracerouteMaxHops {
			continue
		}
		hop := routeHop{Index: index, RTTUS: []int64{}, Timeouts: tracerouteQueries}
		for i := 1; i < len(fields); i++ {
			field := strings.TrimSuffix(fields[i], "!")
			address, parseErr := netip.ParseAddr(field)
			if parseErr == nil {
				hop.Address = address.String()
				continue
			}
			if i+1 < len(fields) && fields[i+1] == "ms" {
				value := strings.TrimSuffix(fields[i], "!")
				rtt, parseErr := strconv.ParseFloat(value, 64)
				if parseErr == nil && rtt >= 0 && rtt <= 60000 {
					hop.RTTUS = append(hop.RTTUS, int64(rtt*1000))
				}
				i++
			}
		}
		hop.Timeouts -= len(hop.RTTUS)
		if hop.Timeouts < 0 {
			hop.Timeouts = 0
		}
		hop.ResponseRate = float64(len(hop.RTTUS)) / tracerouteQueries
		snapshot.Hops = append(snapshot.Hops, hop)
		if hop.Address == target.String() {
			snapshot.Completed = true
			break
		}
	}
	if len(snapshot.Hops) == 0 {
		return snapshot, errors.New("traceroute returned no hops")
	}
	return snapshot, nil
}
