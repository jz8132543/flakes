package main

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/gorilla/websocket"
)

type probeConfig struct {
	ID                  string     `json:"id"`
	Node                string     `json:"node"`
	ControlURL          string     `json:"control_url"`
	LocalControlAddress string     `json:"local_control_address"`
	Source              netip.Addr `json:"source"`
	Interface           string     `json:"interface"`
	ControlPort         uint16     `json:"control_port"`
	ServerKey           string     `json:"server_key"`
	PublicKey           string     `json:"public_key"`
	Fingerprint         string     `json:"fingerprint"`
	Benchmark           bool       `json:"benchmark"`
}

func validProbeConfig(cfg probeConfig) (*url.URL, ed25519.PublicKey, ed25519.PublicKey, tls.Certificate, error) {
	var zeroCert tls.Certificate
	u, err := url.Parse(cfg.ControlURL)
	if err != nil || u.Scheme != "wss" || u.Hostname() == "" || u.Port() == "" || u.Path != controlPath ||
		u.RawQuery != "" || u.Fragment != "" || !validID.MatchString(cfg.ID) || !cfg.Source.IsValid() ||
		!publicIP(cfg.Source) || cfg.Interface == "" || len(cfg.Interface) > 15 || cfg.ControlPort == 0 {
		return nil, nil, nil, zeroCert, errors.New("invalid probe configuration")
	}
	controlPort, err := strconv.ParseUint(u.Port(), 10, 16)
	if err != nil || uint16(controlPort) != cfg.ControlPort {
		return nil, nil, nil, zeroCert, errors.New("control URL port does not match control_port")
	}
	if cfg.Node != "" && !validUUID(cfg.Node) {
		return nil, nil, nil, zeroCert, errors.New("invalid Komari node UUID")
	}
	serverKeyText := cfg.ServerKey
	if serverKeyText == "" {
		body, credentialErr := credential("gateway-public-key")
		if credentialErr != nil {
			return nil, nil, nil, zeroCert, errors.New("missing gateway verification key credential")
		}
		serverKeyText = strings.TrimSpace(string(body))
	}
	serverKey, err := decodeEd25519(serverKeyText)
	if err != nil {
		return nil, nil, nil, zeroCert, errors.New("invalid gateway verification key")
	}
	jobPrivate, err := ed25519Credential[ed25519.PrivateKey]("job-sign-key", true)
	if err != nil {
		return nil, nil, nil, zeroCert, errors.New("invalid job signing credential")
	}
	jobKey := ed25519.PublicKey(jobPrivate.Public().(ed25519.PublicKey))
	if cfg.PublicKey != "" {
		configuredJobKey, keyErr := decodeEd25519(cfg.PublicKey)
		if keyErr != nil || !bytes.Equal(configuredJobKey, jobKey) {
			return nil, nil, nil, zeroCert, errors.New("job signing credential does not match configured public key")
		}
	}
	cert, err := credentialsPair("control-cert", "control-key")
	if err != nil || len(cert.Certificate) == 0 {
		return nil, nil, nil, zeroCert, errors.New("invalid control client certificate")
	}
	leaf, err := x509.ParseCertificate(cert.Certificate[0])
	probeID, validCN := "", false
	if leaf != nil {
		probeID, validCN = probeIDFromCommonName(leaf.Subject.CommonName)
	}
	if err != nil || !validCN || probeID != cfg.ID || !leaf.NotAfter.After(time.Now()) {
		return nil, nil, nil, zeroCert, errors.New("control certificate identity mismatch")
	}
	return u, serverKey, jobKey, cert, nil
}

func decodeEd25519(encoded string) (ed25519.PublicKey, error) {
	if len(encoded) > 256 {
		return nil, errors.New("key too large")
	}
	body, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		block, _ := pem.Decode([]byte(encoded))
		if block == nil {
			return nil, err
		}
		parsed, parseErr := x509.ParsePKIXPublicKey(block.Bytes)
		if parseErr != nil {
			return nil, parseErr
		}
		key, ok := parsed.(ed25519.PublicKey)
		if !ok {
			return nil, errors.New("not Ed25519")
		}
		return key, nil
	}
	if len(body) != ed25519.PublicKeySize {
		return nil, errors.New("invalid Ed25519 key size")
	}
	return ed25519.PublicKey(body), nil
}

func validUUID(value string) bool {
	if len(value) != 36 || value[8] != '-' || value[13] != '-' || value[18] != '-' || value[23] != '-' {
		return false
	}
	for i, c := range value {
		if i == 8 || i == 13 || i == 18 || i == 23 {
			continue
		}
		if !strings.ContainsRune("0123456789abcdef", c) {
			return false
		}
	}
	return true
}

func runProbe(ctx context.Context, cfg probeConfig) error {
	u, serverKey, jobKey, cert, err := validProbeConfig(cfg)
	if err != nil {
		return err
	}
	guard := pathGuard{source: cfg.Source, iface: cfg.Interface}
	if err := physicalProviderLinkFn(cfg.Interface); err != nil {
		return fmt.Errorf("configured interface is not a physical provider interface: %w", err)
	}
	var controlAddr netip.Addr
	var controlSport uint16
	var localControl netip.AddrPort
	if cfg.LocalControlAddress != "" {
		localControl, err = netip.ParseAddrPort(cfg.LocalControlAddress)
		if err != nil || !localControl.Addr().IsLoopback() || localControl.Port() == 0 {
			return errors.New("local control address must be an explicit loopback IP and port")
		}
	} else {
		controlAddr, err = resolveControlAddress(ctx, cfg, u, guard)
		if err != nil {
			return fmt.Errorf("control endpoint public DNS lookup failed: %w", err)
		}
		controlSport = randomSourcePort(0, 0)
	}
	dialer := &net.Dialer{Timeout: 5 * time.Second}
	if cfg.LocalControlAddress == "" {
		dialer.LocalAddr = net.TCPAddrFromAddrPort(netip.AddrPortFrom(cfg.Source, controlSport))
		dialer.Control = guard.control
	}
	conn, _, err := (&websocket.Dialer{HandshakeTimeout: 5 * time.Second,
		TLSClientConfig: &tls.Config{MinVersion: tls.VersionTLS13, Certificates: []tls.Certificate{cert}, ServerName: u.Hostname()},
		NetDialContext: func(ctx context.Context, network, address string) (net.Conn, error) {
			ip, portText, err := net.SplitHostPort(address)
			if err != nil {
				return nil, err
			}
			if cfg.LocalControlAddress != "" {
				port, parseErr := strconv.ParseUint(portText, 10, 16)
				if ip != u.Hostname() || parseErr != nil || uint16(port) != cfg.ControlPort {
					return nil, errors.New("unexpected local control target")
				}
				return dialer.DialContext(ctx, network, localControl.String())
			}
			dst, err := netip.ParseAddr(ip)
			if err != nil {
				if ip != u.Hostname() {
					return nil, errors.New("unexpected unresolved control dial target")
				}
				dst = controlAddr
			}
			if !publicIP(dst) {
				return nil, errors.New("control dial target is not a public address")
			}
			port, err := strconv.ParseUint(portText, 10, 16)
			if err != nil || port == 0 {
				return nil, errors.New("invalid control port")
			}
			if _, err := guard.verify(ctx, dst, controlSport, uint16(port)); err != nil {
				return nil, err
			}
			return dialer.DialContext(ctx, network, net.JoinHostPort(dst.String(), portText))
		}}).DialContext(ctx, u.String(), nil)
	if err != nil {
		return fmt.Errorf("open Komari control session: %w", err)
	}
	defer conn.Close()
	conn.SetReadLimit(maxMessage)
	for {
		message := request{Version: version, Type: "poll", Addresses: []netip.Addr{cfg.Source}, Benchmark: &cfg.Benchmark, PublicKey: jobKey}
		reply, err := exchange(conn, cert, message, serverKey)
		if err != nil {
			return err
		}
		if reply.Job != nil {
			if err := executeJob(ctx, conn, cert, serverKey, cfg, guard, *reply.Job, reply.Certificate); err != nil {
				return err
			}
			throttle := time.NewTimer(120 * time.Millisecond)
			select {
			case <-ctx.Done():
				throttle.Stop()
				return ctx.Err()
			case <-throttle.C:
			}
			continue
		}
		wait := time.NewTimer(5 * time.Second)
		select {
		case <-ctx.Done():
			wait.Stop()
			return ctx.Err()
		case <-wait.C:
		}
	}
}

type dohReply struct {
	Status int `json:"Status"`
	Answer []struct {
		Type int    `json:"type"`
		Data string `json:"data"`
	} `json:"Answer"`
}

func resolveControlAddress(ctx context.Context, cfg probeConfig, endpoint *url.URL, guard pathGuard) (netip.Addr, error) {
	if address, err := netip.ParseAddr(endpoint.Hostname()); err == nil {
		if publicIP(address) && address.Is4() == cfg.Source.Is4() {
			return address, nil
		}
		return netip.Addr{}, errors.New("literal control address is not public or has the wrong family")
	}

	resolver := netip.MustParseAddr("1.1.1.1")
	qtype := 1
	if cfg.Source.Is6() {
		resolver = netip.MustParseAddr("2606:4700:4700::1111")
		qtype = 28
	}
	sport := randomSourcePort(0, qtype)
	if _, err := guard.verify(ctx, resolver, sport, 443); err != nil {
		return netip.Addr{}, fmt.Errorf("public resolver route rejected: %w", err)
	}
	transport := &http.Transport{
		Proxy:             nil,
		TLSClientConfig:   &tls.Config{MinVersion: tls.VersionTLS12, ServerName: "cloudflare-dns.com"},
		DisableKeepAlives: true,
		DialContext: func(ctx context.Context, network, address string) (net.Conn, error) {
			host, port, err := net.SplitHostPort(address)
			if err != nil || host != "cloudflare-dns.com" || port != "443" {
				return nil, errors.New("unexpected DoH transport destination")
			}
			if _, err := guard.verify(ctx, resolver, sport, 443); err != nil {
				return nil, err
			}
			dialer := &net.Dialer{
				Timeout:   5 * time.Second,
				LocalAddr: net.TCPAddrFromAddrPort(netip.AddrPortFrom(cfg.Source, sport)),
				Control:   guard.control,
			}
			return dialer.DialContext(ctx, "tcp", net.JoinHostPort(resolver.String(), "443"))
		},
	}
	defer transport.CloseIdleConnections()
	client := &http.Client{Transport: transport, Timeout: 6 * time.Second}
	query := url.Values{"name": {endpoint.Hostname()}, "type": {fmt.Sprint(qtype)}}
	request, err := http.NewRequestWithContext(ctx, http.MethodGet,
		"https://cloudflare-dns.com/dns-query?"+query.Encode(), nil)
	if err != nil {
		return netip.Addr{}, err
	}
	request.Header.Set("Accept", "application/dns-json")
	response, err := client.Do(request)
	if err != nil {
		return netip.Addr{}, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return netip.Addr{}, fmt.Errorf("DoH returned HTTP %d", response.StatusCode)
	}
	var body bytes.Buffer
	if _, err := io.CopyN(&body, response.Body, 16385); err != nil && !errors.Is(err, io.EOF) {
		return netip.Addr{}, err
	}
	if body.Len() > 16384 {
		return netip.Addr{}, errors.New("DoH response exceeded limit")
	}
	var result dohReply
	if err := json.Unmarshal(body.Bytes(), &result); err != nil || result.Status != 0 {
		return netip.Addr{}, errors.New("invalid or unsuccessful DoH response")
	}
	for _, answer := range result.Answer {
		if answer.Type != qtype {
			continue
		}
		address, err := netip.ParseAddr(answer.Data)
		if err == nil && address.Is4() == cfg.Source.Is4() && publicIP(address) {
			return address, nil
		}
	}
	return netip.Addr{}, errors.New("DNS returned no public address matching source family")
}

func exchange(conn *websocket.Conn, cert tls.Certificate, message request, serverKey ed25519.PublicKey) (response, error) {
	var empty response
	private, err := keyFromPEM(mustCredential("job-sign-key"), true)
	if err != nil {
		return empty, errors.New("invalid job-sign-key")
	}
	signer, ok := private.(ed25519.PrivateKey)
	if !ok {
		return empty, errors.New("job-sign-key must be Ed25519")
	}
	input, err := signMessage(signer, message)
	if err != nil {
		return empty, err
	}
	if err := conn.SetWriteDeadline(time.Now().Add(4 * time.Second)); err != nil {
		return empty, err
	}
	if err := conn.WriteJSON(input); err != nil {
		return empty, err
	}
	if err := conn.SetReadDeadline(time.Now().Add(8 * time.Second)); err != nil {
		return empty, err
	}
	var signedReply signed
	if err := conn.ReadJSON(&signedReply); err != nil {
		return empty, err
	}
	if err := signedReply.decode(serverKey, &empty); err != nil || empty.Version != version {
		return response{}, errors.New("invalid signed gateway response")
	}
	return empty, nil
}

func mustCredential(name string) []byte {
	body, err := credential(name)
	if err != nil {
		return nil
	}
	return body
}

func executeJob(ctx context.Context, control *websocket.Conn, controlCert tls.Certificate, serverKey ed25519.PublicKey,
	cfg probeConfig, guard pathGuard, j job, certificate string) error {
	if !j.valid(cfg.ID, time.Now()) {
		return errors.New("gateway sent invalid or expired job")
	}
	if j.Role == "listen" && j.Destination.IP != cfg.Source || j.Role == "measure" && j.Source.IP != cfg.Source {
		return errors.New("job endpoint does not match the configured public source address")
	}
	der, err := base64.StdEncoding.DecodeString(certificate)
	if err != nil || len(der) > 8192 {
		return errors.New("invalid short-lived task certificate")
	}
	leaf, ca, err := taskCertificates(der)
	if err != nil || leaf.NotAfter.After(time.UnixMilli(j.Deadline)) || leaf.NotAfter.Before(time.Now()) || !peerURI(j, leaf, cfg.ID) {
		return errors.New("task certificate scope mismatch")
	}
	if j.Role == "listen" {
		return acceptMeasurement(ctx, control, controlCert, serverKey, cfg, guard, j, leaf, ca)
	}
	if j.Kind == "route" {
		return measureRoute(ctx, control, controlCert, serverKey, cfg, guard, j, leaf, ca)
	}
	return measure(ctx, control, controlCert, serverKey, cfg, guard, j, leaf, ca)
}

func taskCertificates(bundle []byte) (*x509.Certificate, *x509.Certificate, error) {
	block, rest := pem.Decode(bundle)
	if block == nil || block.Type != "CERTIFICATE" {
		return nil, nil, errors.New("invalid task certificate bundle")
	}
	leaf, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		return nil, nil, err
	}
	block, rest = pem.Decode(rest)
	if block == nil || block.Type != "CERTIFICATE" || len(bytes.TrimSpace(rest)) != 0 {
		return nil, nil, errors.New("task CA missing")
	}
	ca, err := x509.ParseCertificate(block.Bytes)
	if err != nil || !ca.IsCA || leaf.CheckSignatureFrom(ca) != nil {
		return nil, nil, errors.New("invalid task CA")
	}
	return leaf, ca, nil
}

func acceptMeasurement(ctx context.Context, control *websocket.Conn, controlCert tls.Certificate,
	serverKey ed25519.PublicKey, cfg probeConfig, guard pathGuard, j job, leaf, ca *x509.Certificate) error {
	var listener net.Listener
	start := uint16(portMin)
	var offset [1]byte
	if _, err := rand.Read(offset[:]); err == nil {
		start += uint16(offset[0]) % uint16(portMax-portMin+1)
	}
	for index := uint16(0); index <= uint16(portMax-portMin); index++ {
		port := uint16(portMin) + (start-uint16(portMin)+index)%uint16(portMax-portMin+1)
		address := net.JoinHostPort(cfg.Source.String(), strconv.Itoa(int(port)))
		lc := net.ListenConfig{Control: guard.control}
		candidate, err := lc.Listen(ctx, "tcp", address)
		if err == nil {
			listener = candidate
			break
		}
	}
	if listener == nil {
		return sendReady(control, controlCert, serverKey, j, 0)
	}
	defer listener.Close()
	port := uint16(listener.Addr().(*net.TCPAddr).Port)
	if _, err := guard.verify(ctx, j.Source.IP, 0, port); err != nil {
		return sendReady(control, controlCert, serverKey, j, 0)
	}
	if err := sendReady(control, controlCert, serverKey, j, port); err != nil {
		return err
	}
	stop := context.AfterFunc(ctx, func() { _ = listener.Close() })
	defer stop()
	_ = listener.(*net.TCPListener).SetDeadline(time.UnixMilli(j.Deadline))
	pool := x509.NewCertPool()
	pool.AddCert(ca)
	privateKey, err := ed25519Credential[ed25519.PrivateKey]("job-sign-key", true)
	if err != nil {
		return err
	}
	tlsCert := tls.Certificate{Certificate: [][]byte{leaf.Raw}, PrivateKey: privateKey, Leaf: leaf}
	connections := 1
	if j.Kind == "latency" {
		connections = j.Count
		if connections < 1 || connections > 5 {
			return errors.New("unsupported latency sample count")
		}
	}
	for accepted, attempts := 0, 0; accepted < connections; attempts++ {
		if attempts >= connections+8 {
			return nil
		}
		conn, err := listener.Accept()
		if err != nil {
			// Only the measuring peer owns the result lease.
			return ctx.Err()
		}
		_ = conn.SetDeadline(time.UnixMilli(j.Deadline))
		stopConn := context.AfterFunc(ctx, func() { _ = conn.Close() })
		remote, ok := conn.RemoteAddr().(*net.TCPAddr)
		if !ok || remote.AddrPort().Addr().Unmap() != j.Source.IP.Unmap() {
			stopConn()
			_ = conn.Close()
			continue
		}
		if _, err := guard.verify(ctx, j.Source.IP, port, uint16(remote.Port)); err != nil {
			stopConn()
			_ = conn.Close()
			return nil
		}
		tlsConn := tls.Server(conn, &tls.Config{
			MinVersion:   tls.VersionTLS13,
			Certificates: []tls.Certificate{tlsCert},
			ClientAuth:   tls.RequireAndVerifyClientCert,
			ClientCAs:    pool,
			VerifyConnection: func(cs tls.ConnectionState) error {
				if len(cs.PeerCertificates) != 1 || !peerURI(j, cs.PeerCertificates[0], j.Source.ProbeID) {
					return errors.New("task peer identity mismatch")
				}
				return nil
			},
		})
		handshake, cancel := context.WithTimeout(ctx, 3*time.Second)
		err = tlsConn.HandshakeContext(handshake)
		cancel()
		if err == nil {
			accepted++
		}
		if err == nil && j.Kind == "benchmark" {
			err = completeBenchmarkServer(tlsConn, j.Bytes)
		}
		stopConn()
		_ = tlsConn.Close()
		if ctx.Err() != nil {
			return ctx.Err()
		}
	}
	return nil
}

func completeBenchmarkServer(conn net.Conn, size int) error {
	if size != benchmarkSize {
		return errors.New("unsupported benchmark size")
	}
	if _, err := io.CopyN(io.Discard, conn, benchmarkSize); err != nil {
		return err
	}
	if _, err := conn.Write([]byte("ACK1")); err != nil {
		return err
	}
	if err := readBenchmarkFrame(conn, "GET1"); err != nil {
		return err
	}
	return writeBenchmarkPayload(conn)
}

func writeBenchmarkPayload(conn net.Conn) error {
	chunk := make([]byte, 64*1024)
	for remaining := benchmarkSize; remaining > 0; remaining -= len(chunk) {
		n, err := conn.Write(chunk)
		if err != nil {
			return err
		}
		if n != len(chunk) {
			return io.ErrShortWrite
		}
	}
	return nil
}

func readBenchmarkFrame(conn net.Conn, want string) error {
	var frame [4]byte
	if _, err := io.ReadFull(conn, frame[:]); err != nil {
		return err
	}
	if string(frame[:]) != want {
		return errors.New("invalid benchmark confirmation")
	}
	return nil
}

func benchmarkTransfer(conn net.Conn) (benchmark, error) {
	// Measure application goodput, including the control round trip in each direction.
	start := time.Now()
	if err := writeBenchmarkPayload(conn); err != nil {
		return benchmark{}, err
	}
	if err := readBenchmarkFrame(conn, "ACK1"); err != nil {
		return benchmark{}, err
	}
	upload := time.Since(start).Microseconds()
	start = time.Now()
	if _, err := conn.Write([]byte("GET1")); err != nil {
		return benchmark{}, err
	}
	if _, err := io.CopyN(io.Discard, conn, benchmarkSize); err != nil {
		return benchmark{}, err
	}
	download := time.Since(start).Microseconds()
	if upload <= 0 || download <= 0 {
		return benchmark{}, errors.New("benchmark duration below clock resolution")
	}
	return benchmark{Timing: "ack-v1", UploadUS: upload, DownloadUS: download, Bytes: benchmarkSize}, nil
}

func sendReady(conn *websocket.Conn, cert tls.Certificate, serverKey ed25519.PublicKey, j job, port uint16) error {
	return exchangeControl(conn, cert, serverKey, request{Version: version, Type: "ready", ID: j.ID, Nonce: j.Nonce, Port: &port})
}

func measure(ctx context.Context, control *websocket.Conn, controlCert tls.Certificate, serverKey ed25519.PublicKey,
	cfg probeConfig, guard pathGuard, j job, serverLeaf, ca *x509.Certificate) error {
	if j.Kind == "benchmark" {
		return measureBenchmark(ctx, control, controlCert, serverKey, cfg, guard, j, serverLeaf, ca)
	}
	port := j.Port
	dest := j.Destination.IP
	deadline := time.UnixMilli(j.Deadline)
	samples := make([]sample, 0, j.Count)
	started := time.Now()
	pool := x509.NewCertPool()
	pool.AddCert(ca)
	key, err := ed25519Credential[ed25519.PrivateKey]("job-sign-key", true)
	if err != nil {
		return err
	}
	cert := tls.Certificate{Certificate: [][]byte{serverLeaf.Raw}, PrivateKey: key, Leaf: serverLeaf}
	for i := 0; i < j.Count; i++ {
		if err := ctx.Err(); err != nil {
			return err
		}
		sport := randomSourcePort(j.ID, i)
		identity, verr := guard.verify(ctx, dest, sport, port)
		if verr != nil {
			return sendResult(control, controlCert, serverKey, j, measurement{Status: "non_public_path"})
		}
		left := time.Until(deadline)
		if left <= 0 {
			break
		}
		timeout := 3 * time.Second
		if left < timeout {
			timeout = left
		}
		d := &net.Dialer{Timeout: timeout, LocalAddr: net.TCPAddrFromAddrPort(netip.AddrPortFrom(cfg.Source, sport)), Control: guard.control}
		addr := net.JoinHostPort(dest.String(), strconv.Itoa(int(port)))
		begin := time.Now()
		raw, e := d.DialContext(ctx, "tcp", addr)
		dialRTT := time.Since(begin).Microseconds()
		outcome := "received"
		var rtt *int64
		connected := e == nil
		if connected {
			tc := tls.Client(raw, &tls.Config{MinVersion: tls.VersionTLS13, Certificates: []tls.Certificate{cert}, RootCAs: pool, ServerName: dest.String(), VerifyConnection: func(cs tls.ConnectionState) error {
				if len(cs.PeerCertificates) != 1 || !peerURI(j, cs.PeerCertificates[0], j.Destination.ProbeID) {
					return errors.New("task peer identity mismatch")
				}
				return nil
			}})
			handshakeDeadline := time.Now().Add(timeout)
			if deadline.Before(handshakeDeadline) {
				handshakeDeadline = deadline
			}
			handshakeCtx, cancel := context.WithDeadline(ctx, handshakeDeadline)
			e = tc.HandshakeContext(handshakeCtx)
			cancel()
			_ = tc.Close()
		}
		if e != nil {
			outcome = "connection_error"
			if connected {
				outcome = "protocol_error"
			} else if ne, ok := e.(net.Error); ok && ne.Timeout() {
				outcome = "timeout"
			}
		} else {
			v := dialRTT
			rtt = &v
		}
		samples = append(samples, sample{Outcome: outcome, RTT: rtt, Path: identity})
		if i+1 < j.Count {
			wait := time.Second
			if remaining := time.Until(deadline); remaining < wait {
				wait = remaining
			}
			if wait <= 0 {
				break
			}
			timer := time.NewTimer(wait)
			select {
			case <-ctx.Done():
				timer.Stop()
				return ctx.Err()
			case <-timer.C:
			}
		}
	}
	if len(samples) != j.Count {
		return sendResult(control, controlCert, serverKey, j, measurement{Status: "unavailable"})
	}
	return sendResult(control, controlCert, serverKey, j, measurement{Status: "measured", Samples: samples, MeasuredAt: time.Now().UnixMilli(), DurationMS: time.Since(started).Milliseconds()})
}

func measureBenchmark(ctx context.Context, control *websocket.Conn, controlCert tls.Certificate, serverKey ed25519.PublicKey,
	cfg probeConfig, guard pathGuard, j job, serverLeaf, ca *x509.Certificate) error {
	if j.Bytes != benchmarkSize || j.Port < portMin || j.Port > portMax {
		return errors.New("unsupported benchmark task")
	}
	sport := randomSourcePort(j.ID, 0)
	identity, err := guard.verify(ctx, j.Destination.IP, sport, j.Port)
	if err != nil {
		return sendResult(control, controlCert, serverKey, j, measurement{Status: "non_public_path"})
	}
	key, err := ed25519Credential[ed25519.PrivateKey]("job-sign-key", true)
	if err != nil {
		return err
	}
	pool := x509.NewCertPool()
	pool.AddCert(ca)
	deadline := time.UnixMilli(j.Deadline)
	left := time.Until(deadline)
	if left <= 0 {
		return sendResult(control, controlCert, serverKey, j, measurement{Status: "unavailable"})
	}
	if left > 10*time.Second {
		left = 10 * time.Second
	}
	dialer := &net.Dialer{Timeout: left, LocalAddr: net.TCPAddrFromAddrPort(netip.AddrPortFrom(cfg.Source, sport)), Control: guard.control}
	begin := time.Now()
	raw, err := dialer.DialContext(ctx, "tcp", net.JoinHostPort(j.Destination.IP.String(), strconv.Itoa(int(j.Port))))
	dialRTT := time.Since(begin).Microseconds()
	if err != nil {
		return sendResult(control, controlCert, serverKey, j, measurement{Status: "unavailable"})
	}
	defer raw.Close()
	tlsConn := tls.Client(raw, &tls.Config{
		MinVersion:   tls.VersionTLS13,
		Certificates: []tls.Certificate{{Certificate: [][]byte{serverLeaf.Raw}, PrivateKey: key, Leaf: serverLeaf}},
		RootCAs:      pool,
		ServerName:   j.Destination.IP.String(),
		VerifyConnection: func(cs tls.ConnectionState) error {
			if len(cs.PeerCertificates) != 1 || !peerURI(j, cs.PeerCertificates[0], j.Destination.ProbeID) {
				return errors.New("task peer identity mismatch")
			}
			return nil
		},
	})
	_ = tlsConn.SetDeadline(deadline)
	if err := tlsConn.HandshakeContext(ctx); err != nil {
		return sendResult(control, controlCert, serverKey, j, measurement{Status: "unavailable"})
	}
	stop := context.AfterFunc(ctx, func() { _ = raw.Close() })
	defer stop()
	b, err := benchmarkTransfer(tlsConn)
	if err != nil || dialRTT < 1 {
		return sendResult(control, controlCert, serverKey, j, measurement{Status: "unavailable"})
	}
	b.RTT, b.Path = dialRTT, identity
	return sendResult(control, controlCert, serverKey, j, measurement{
		Status:     "measured",
		DurationMS: time.Since(begin).Milliseconds(),
		Benchmark:  &b,
	})
}

func randomSourcePort(jobID int64, sampleIndex int) uint16 {
	var random [1]byte
	if _, err := rand.Read(random[:]); err == nil {
		return uint16(portMin) + (uint16(random[0])+uint16(jobID)+uint16(sampleIndex))%uint16(portMax-portMin+1)
	}
	return uint16(portMin) + (uint16(jobID)+uint16(sampleIndex))%uint16(portMax-portMin+1)
}

func exchangeControl(conn *websocket.Conn, cert tls.Certificate, serverKey ed25519.PublicKey, msg request) error {
	_, err := exchange(conn, cert, msg, serverKey)
	return err
}
func sendResult(conn *websocket.Conn, cert tls.Certificate, serverKey ed25519.PublicKey, j job, result measurement) error {
	return exchangeControl(conn, cert, serverKey, resultRequest(j, result))
}

func resultRequest(j job, result measurement) request {
	result.Version = version
	result.ID = j.ID
	result.Nonce = j.Nonce
	result.MeasuredAt = time.Now().UnixMilli()
	if result.Samples == nil {
		result.Samples = []sample{}
	}
	port := uint16(0)
	return request{Version: version, Type: "result", ID: j.ID, Nonce: j.Nonce, Port: &port, Result: &result}
}
