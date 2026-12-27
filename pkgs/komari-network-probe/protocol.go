package main

import (
	"bytes"
	"crypto/ed25519"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"net/netip"
	"net/url"
	"regexp"
	"strings"
	"time"
)

const (
	version       = 1
	controlPath   = "/v1/session"
	pluginPath    = "/komari-network-quality/v1/control"
	maxMessage    = 32768
	portMin       = 49152
	portMax       = 49215
	benchmarkSize = 4 * 1024 * 1024
)

var (
	validID    = regexp.MustCompile(`^[a-z0-9][a-z0-9-]{0,39}$`)
	validNonce = regexp.MustCompile(`^[0-9a-f]{32}$`)
)

type endpoint struct {
	ProbeID string     `json:"probe_id"`
	IP      netip.Addr `json:"ip"`
}

type job struct {
	Version     int      `json:"version"`
	ID          int64    `json:"id"`
	Nonce       string   `json:"nonce"`
	Kind        string   `json:"kind"`
	Role        string   `json:"role"`
	Node        string   `json:"node"`
	Target      string   `json:"target_id"`
	Carrier     string   `json:"carrier"`
	Province    string   `json:"province"`
	Direction   string   `json:"direction"`
	Family      int      `json:"address_family"`
	Protocol    string   `json:"protocol"`
	Profile     string   `json:"payload_profile"`
	Bytes       int      `json:"payload_bytes"`
	Count       int      `json:"sample_count"`
	IntervalMS  int      `json:"interval_ms"`
	IssuedAt    int64    `json:"issued_at"`
	Deadline    int64    `json:"deadline"`
	Source      endpoint `json:"source"`
	Destination endpoint `json:"destination"`
	Port        uint16   `json:"port"`
}

func (j job) valid(recipient string, now time.Time) bool {
	if j.Version != version || j.ID < 1 || !validNonce.MatchString(j.Nonce) || !validID.MatchString(j.Target) ||
		!validID.MatchString(j.Source.ProbeID) || !validID.MatchString(j.Destination.ProbeID) || j.Source.ProbeID == j.Destination.ProbeID ||
		j.Source.IP == j.Destination.IP || !publicIP(j.Source.IP) || !publicIP(j.Destination.IP) ||
		ipFamily(j.Source.IP) != j.Family || ipFamily(j.Destination.IP) != j.Family || j.Protocol != "tcp" ||
		(j.Direction != "mainland_to_node" && j.Direction != "node_to_mainland") ||
		j.IssuedAt < now.UnixMilli()-60000 || j.IssuedAt > now.UnixMilli()+5000 ||
		j.Deadline < now.UnixMilli()+1000 || j.Deadline <= j.IssuedAt || j.Deadline-j.IssuedAt > 50000 || j.IntervalMS != 1000 {
		return false
	}
	switch j.Role {
	case "listen":
		if j.Port != 0 || j.Destination.ProbeID != recipient {
			return false
		}
	case "measure":
		if j.Source.ProbeID != recipient || (j.Kind != "route" && (j.Port < portMin || j.Port > portMax)) {
			return false
		}
	default:
		return false
	}
	return (j.Kind == "latency" && j.Profile == "tcp-connect" && j.Count == 5 && j.Bytes == 0) ||
		(j.Kind == "benchmark" && j.Profile == "tcp-throughput" && j.Count == 0 && j.Bytes == benchmarkSize) ||
		(j.Kind == "route" && j.Profile == "traceroute" && j.Count == 0 && j.Bytes == 0)
}

func (j job) taskURI(probe string) string {
	return fmt.Sprintf("urn:komari-network-quality:task:%d:%s:%s", j.ID, j.Nonce, probe)
}

func ipFamily(ip netip.Addr) int {
	if ip.Is4() {
		return 4
	}
	return 6
}

func probeIDFromCommonName(commonName string) (string, bool) {
	if !strings.HasSuffix(commonName, "-probe") {
		return "", false
	}
	id := strings.TrimSuffix(commonName, "-probe")
	return id, validID.MatchString(id)
}

type sample struct {
	Outcome string       `json:"outcome"`
	RTT     *int64       `json:"rtt_us"`
	Path    pathIdentity `json:"path"`
}

type benchmark struct {
	Timing     string       `json:"timing"`
	UploadUS   int64        `json:"upload_us"`
	DownloadUS int64        `json:"download_us"`
	Bytes      int          `json:"bytes"`
	RTT        int64        `json:"rtt_us"`
	Path       pathIdentity `json:"path"`
}

type routeHop struct {
	Index        int     `json:"index"`
	Address      string  `json:"address,omitempty"`
	RTTUS        []int64 `json:"rtt_us"`
	Timeouts     int     `json:"timeouts"`
	ResponseRate float64 `json:"response_rate"`
}

type routeSnapshot struct {
	Tool          string       `json:"tool"`
	Target        string       `json:"target"`
	AddressFamily int          `json:"address_family"`
	Completed     bool         `json:"completed"`
	Hops          []routeHop   `json:"hops"`
	Raw           string       `json:"raw,omitempty"`
	Path          pathIdentity `json:"path"`
}

type measurement struct {
	Version    int            `json:"version"`
	ID         int64          `json:"id"`
	Nonce      string         `json:"nonce"`
	MeasuredAt int64          `json:"measured_at"`
	DurationMS int64          `json:"duration_ms"`
	Status     string         `json:"status"`
	Samples    []sample       `json:"samples"`
	Benchmark  *benchmark     `json:"benchmark,omitempty"`
	Route      *routeSnapshot `json:"route,omitempty"`
}

type request struct {
	Version   int          `json:"version"`
	Type      string       `json:"type"`
	Addresses []netip.Addr `json:"addresses,omitempty"`
	Benchmark *bool        `json:"benchmark,omitempty"`
	PublicKey []byte       `json:"job_key,omitempty"`
	ID        int64        `json:"id,omitempty"`
	Nonce     string       `json:"nonce,omitempty"`
	Port      *uint16      `json:"port,omitempty"`
	Result    *measurement `json:"result,omitempty"`
}

type signed struct {
	Payload   string `json:"payload"`
	Signature []byte `json:"signature"`
}

func signMessage(key ed25519.PrivateKey, value any) (signed, error) {
	body, err := json.Marshal(value)
	if err != nil {
		return signed{}, err
	}
	return signed{Payload: string(body), Signature: ed25519.Sign(key, body)}, nil
}

func (s signed) decode(key ed25519.PublicKey, dest any) error {
	if len(s.Payload) > maxMessage || len(s.Signature) != ed25519.SignatureSize ||
		!ed25519.Verify(key, []byte(s.Payload), s.Signature) {
		return errors.New("invalid message signature")
	}
	return decodeJSON([]byte(s.Payload), dest)
}

func decodeJSON(body []byte, dest any) error {
	d := json.NewDecoder(bytes.NewReader(body))
	d.DisallowUnknownFields()
	if err := d.Decode(dest); err != nil {
		return err
	}
	if d.Decode(new(any)) != io.EOF {
		return errors.New("trailing data")
	}
	return nil
}

func publicPEM(key ed25519.PublicKey) string {
	der, _ := x509.MarshalPKIXPublicKey(key)
	return string(pem.EncodeToMemory(&pem.Block{Type: "PUBLIC KEY", Bytes: der}))
}

func peerURI(j job, leaf *x509.Certificate, peer string) bool {
	return len(leaf.URIs) == 1 && leaf.URIs[0].String() == j.taskURI(peer)
}

type response struct {
	Version     int    `json:"version"`
	Job         *job   `json:"job,omitempty"`
	Certificate string `json:"certificate,omitempty"`
	Error       string `json:"error,omitempty"`
}

func (r response) certDER() ([]byte, error) {
	return base64.StdEncoding.DecodeString(r.Certificate)
}

func taskURI(j job, probe string) *url.URL {
	return &url.URL{Scheme: "urn", Opaque: j.taskURI(probe)[4:]}
}
