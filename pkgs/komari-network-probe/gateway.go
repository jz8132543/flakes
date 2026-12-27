package main

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"log"
	"math/big"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"sync"
	"time"

	"github.com/gorilla/websocket"
)

type gatewayConfig struct {
	Listen      netip.AddrPort `json:"listen"`
	LocalListen netip.AddrPort `json:"local_listen"`
	KomariPort  uint16         `json:"komari_port"`
}

type gateway struct {
	pluginURL string
	hmacKey   []byte
	signer    ed25519.PrivateKey
	authority tls.Certificate
	client    *http.Client
	sessions  sync.Map
	capacity  chan struct{}
}

func runGateway(ctx context.Context, cfg gatewayConfig) error {
	if !cfg.Listen.IsValid() || (!cfg.Listen.Addr().IsUnspecified() && !publicIP(cfg.Listen.Addr())) ||
		cfg.Listen.Port() == 0 || cfg.KomariPort == 0 || cfg.KomariPort == cfg.Listen.Port() {
		return errors.New("gateway must bind to an explicit wildcard or public address with a distinct Komari port")
	}
	if cfg.LocalListen.IsValid() && (!cfg.LocalListen.Addr().IsLoopback() || cfg.LocalListen.Port() == 0 ||
		cfg.LocalListen.Port() == cfg.KomariPort || cfg.LocalListen.Port() == cfg.Listen.Port()) {
		return errors.New("local gateway listener must be a distinct loopback address")
	}
	serverKey, err := credentialsPair("ingress-cert", "ingress-key")
	if err != nil {
		return err
	}
	controlCA, err := rootsFromFile("control-ca")
	if err != nil {
		return err
	}
	authority, err := credentialsPair("task-ca", "task-ca-key")
	if err != nil {
		return err
	}
	if !authority.Leaf.IsCA || authority.Leaf.KeyUsage&x509.KeyUsageCertSign == 0 {
		return errors.New("task-ca must be a signing CA")
	}
	signer, err := ed25519Credential[ed25519.PrivateKey]("job-sign-key", true)
	if err != nil {
		return err
	}
	keyFile, err := credential("gateway-auth")
	if err != nil {
		return err
	}
	shared, err := hex.DecodeString(string(bytes.TrimSpace(keyFile)))
	if err != nil || len(shared) != 32 {
		return errors.New("invalid gateway-auth key")
	}
	g := &gateway{
		pluginURL: fmt.Sprintf("http://127.0.0.1:%d%s", cfg.KomariPort, pluginPath),
		hmacKey:   shared, signer: signer, authority: authority, capacity: make(chan struct{}, 128),
		client: &http.Client{Timeout: 4 * time.Second, Transport: &http.Transport{MaxIdleConnsPerHost: 8, IdleConnTimeout: 30 * time.Second},
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }},
	}
	listener, err := net.Listen("tcp", cfg.Listen.String())
	if err != nil {
		return err
	}
	listeners := []net.Listener{listener}
	if cfg.LocalListen.IsValid() {
		local, err := net.Listen("tcp", cfg.LocalListen.String())
		if err != nil {
			_ = listener.Close()
			return err
		}
		listeners = append(listeners, local)
	}
	server := &http.Server{
		Handler: http.HandlerFunc(g.serve), BaseContext: func(net.Listener) context.Context { return ctx },
		TLSConfig: &tls.Config{MinVersion: tls.VersionTLS13, ClientAuth: tls.RequireAndVerifyClientCert,
			ClientCAs: controlCA, Certificates: []tls.Certificate{serverKey}},
		ReadHeaderTimeout: 4 * time.Second, ReadTimeout: 5 * time.Second, WriteTimeout: 5 * time.Second,
		IdleTimeout: 10 * time.Second, MaxHeaderBytes: 8192,
	}
	stop := context.AfterFunc(ctx, func() { _ = server.Close() })
	defer stop()
	errorsCh := make(chan error, len(listeners))
	for _, listener := range listeners {
		go func(listener net.Listener) {
			errorsCh <- server.ServeTLS(listener, "", "")
		}(listener)
	}
	err = <-errorsCh
	_ = server.Close()
	for range listeners[1:] {
		<-errorsCh
	}
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if errors.Is(err, http.ErrServerClosed) {
		return errors.New("gateway listener exited unexpectedly")
	}
	return err
}

func (g *gateway) serve(w http.ResponseWriter, r *http.Request) {
	if r.Method != "GET" || r.URL.Path != controlPath || r.URL.RawQuery != "" || r.Header.Get("Origin") != "" ||
		r.TLS == nil || len(r.TLS.VerifiedChains) == 0 || !websocket.IsWebSocketUpgrade(r) {
		http.NotFound(w, r)
		return
	}
	leaf := r.TLS.PeerCertificates[0]
	id, validIdentity := probeIDFromCommonName(leaf.Subject.CommonName)
	if !validIdentity {
		http.Error(w, "invalid probe certificate", http.StatusForbidden)
		return
	}
	select {
	case g.capacity <- struct{}{}:
		defer func() { <-g.capacity }()
	default:
		http.Error(w, "too many sessions", http.StatusServiceUnavailable)
		return
	}
	fingerprint := fmt.Sprintf("%x", sha256.Sum256(leaf.Raw))
	if _, busy := g.sessions.LoadOrStore(fingerprint, true); busy {
		http.Error(w, "probe certificate already connected", http.StatusConflict)
		return
	}
	defer g.sessions.Delete(fingerprint)
	upgrader := websocket.Upgrader{HandshakeTimeout: 3 * time.Second, ReadBufferSize: 4096, WriteBufferSize: 4096}
	conn, err := upgrader.Upgrade(w, r, nil)
	if err != nil {
		return
	}
	defer conn.Close()
	stop := context.AfterFunc(r.Context(), func() { _ = conn.Close() })
	defer stop()
	conn.SetReadLimit(2 * maxMessage)
	var lastPoll time.Time
	var jobKey ed25519.PublicKey
	for {
		// A listener can be occupied for the entire 50-second lease.
		_ = conn.SetReadDeadline(time.Now().Add(60 * time.Second))
		kind, body, err := conn.ReadMessage()
		if err != nil || kind != websocket.TextMessage || time.Now().After(leaf.NotAfter) {
			return
		}
		var envelope signed
		var msg request
		if decodeJSON(body, &envelope) != nil || len(envelope.Payload) > maxMessage {
			log.Printf("rejected invalid request from probe %s", id)
			return
		}
		var unsigned request
		if decodeJSON([]byte(envelope.Payload), &unsigned) != nil || unsigned.Version != version ||
			(unsigned.Type != "poll" && unsigned.Type != "ready" && unsigned.Type != "result") {
			log.Printf("rejected invalid request from probe %s", id)
			return
		}
		if unsigned.Type == "poll" {
			if len(unsigned.PublicKey) != ed25519.PublicKeySize {
				log.Printf("rejected invalid probe key rotation from %s", id)
				return
			}
			if jobKey == nil {
				jobKey = append(ed25519.PublicKey(nil), unsigned.PublicKey...)
			} else if !bytes.Equal(jobKey, unsigned.PublicKey) {
				log.Printf("rejected invalid probe key rotation from %s", id)
				return
			}
		}
		if jobKey == nil || envelope.decode(jobKey, &msg) != nil || msg.Version != version ||
			(msg.Type != "poll" && msg.Type != "ready" && msg.Type != "result") {
			log.Printf("rejected invalid request from probe %s", id)
			return
		}
		if msg.Type == "poll" {
			if !lastPoll.IsZero() && time.Since(lastPoll) < 100*time.Millisecond {
				return
			}
			lastPoll = time.Now()
		}
		reply, err := g.relay(r.Context(), id, fingerprint, jobKey, envelope)
		if err != nil {
			log.Printf("Komari control relay unavailable for probe %s", id)
			return
		}
		if reply.Job != nil {
			if msg.Type != "poll" || !reply.Job.valid(id, time.Now()) {
				return
			}
			der, err := g.issue(*reply.Job, id, ed25519.PublicKey(msg.PublicKey), time.Now())
			if err != nil {
				log.Printf("task certificate issuance failed for probe %s", id)
				return
			}
			bundle := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
			bundle = append(bundle, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: g.authority.Certificate[0]})...)
			reply.Certificate = base64.StdEncoding.EncodeToString(bundle)
		}
		signedReply, err := signMessage(g.signer, reply)
		_ = conn.SetWriteDeadline(time.Now().Add(4 * time.Second))
		if err != nil || conn.WriteJSON(signedReply) != nil || reply.Error != "" {
			return
		}
	}
}

func (g *gateway) mac(contents []byte) string {
	m := hmac.New(sha256.New, g.hmacKey)
	m.Write(contents)
	return hex.EncodeToString(m.Sum(nil))
}

func (g *gateway) relay(ctx context.Context, id, fingerprint string, key ed25519.PublicKey, input signed) (response, error) {
	var reply response
	nonce := make([]byte, 16)
	if _, err := rand.Read(nonce); err != nil {
		return reply, err
	}
	nonceString := hex.EncodeToString(nonce)
	body, err := json.Marshal(struct {
		Version     int    `json:"version"`
		ProbeID     string `json:"probe_id"`
		Fingerprint string `json:"cert_sha256"`
		PublicKey   string `json:"public_key"`
		IssuedAt    int64  `json:"issued_at"`
		Nonce       string `json:"nonce"`
		signed
	}{version, id, fingerprint, publicPEM(key), time.Now().UnixMilli(), nonceString, input})
	if err != nil || len(body) > 65536 {
		return reply, errors.New("invalid relay body")
	}
	req, err := http.NewRequestWithContext(ctx, "POST", g.pluginURL, bytes.NewReader(body))
	if err != nil {
		return reply, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-Komari-NQ-Proof", g.mac(append([]byte("request-v1\n"), body...)))
	res, err := g.client.Do(req)
	if err != nil {
		return reply, err
	}
	defer res.Body.Close()
	body, err = io.ReadAll(io.LimitReader(res.Body, 8193))
	if err != nil || len(body) > 8192 || res.StatusCode != 200 || !hmac.Equal([]byte(res.Header.Get("X-Komari-NQ-Proof")),
		[]byte(g.mac(append([]byte("response-v1\n"+nonceString+"\n"), body...)))) {
		return reply, errors.New("invalid plugin response")
	}
	return reply, decodeJSON(body, &reply)
}

func (g *gateway) issue(j job, probe string, key ed25519.PublicKey, now time.Time) ([]byte, error) {
	address := j.Source.IP
	usage := x509.ExtKeyUsageClientAuth
	if j.Role == "listen" {
		address = j.Destination.IP
		usage = x509.ExtKeyUsageServerAuth
	}
	serial, err := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 128))
	if err != nil {
		return nil, err
	}
	deadline := time.UnixMilli(j.Deadline)
	if g.authority.Leaf.NotAfter.Before(deadline) || now.Before(g.authority.Leaf.NotBefore) {
		return nil, errors.New("task CA not valid for lease")
	}
	leaf := &x509.Certificate{SerialNumber: serial, NotBefore: now.Add(-5 * time.Second), NotAfter: deadline,
		IPAddresses: []net.IP{address.AsSlice()}, URIs: []*url.URL{taskURI(j, probe)},
		KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{usage}, BasicConstraintsValid: true}
	return x509.CreateCertificate(rand.Reader, leaf, g.authority.Leaf, key, g.authority.PrivateKey)
}
