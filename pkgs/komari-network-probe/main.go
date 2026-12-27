package main

import (
	"context"
	"crypto/ed25519"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net/netip"
	"os"
	"os/signal"
	"path/filepath"
	"syscall"
	"time"
)

func credential(name string) ([]byte, error) {
	dir := os.Getenv("CREDENTIALS_DIRECTORY")
	if !filepath.IsAbs(dir) {
		return nil, errors.New("CREDENTIALS_DIRECTORY must be absolute")
	}
	return readBounded(filepath.Join(dir, name))
}

func readBounded(file string) ([]byte, error) {
	f, err := os.Open(file)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	body, err := io.ReadAll(io.LimitReader(f, 1+65536))
	if len(body) > 65536 {
		return nil, errors.New("file too large")
	}
	return body, err
}

func credentialsPair(certName, keyName string) (tls.Certificate, error) {
	cert, err := credential(certName)
	if err != nil {
		return tls.Certificate{}, err
	}
	key, err := credential(keyName)
	if err != nil {
		return tls.Certificate{}, err
	}
	pair, err := tls.X509KeyPair(cert, key)
	if err != nil {
		return tls.Certificate{}, err
	}
	if len(pair.Certificate) == 0 {
		return tls.Certificate{}, errors.New("certificate chain is empty")
	}
	pair.Leaf, err = x509.ParseCertificate(pair.Certificate[0])
	if err != nil {
		return tls.Certificate{}, err
	}
	return pair, nil
}

func keyFromPEM(body []byte, private bool) (any, error) {
	b, rest := pem.Decode(body)
	if b == nil || len(rest) != 0 {
		return nil, errors.New("expected one PEM key")
	}
	if private {
		return x509.ParsePKCS8PrivateKey(b.Bytes)
	}
	return x509.ParsePKIXPublicKey(b.Bytes)
}

func rootsFromFile(name string) (*x509.CertPool, error) {
	cert, err := credential(name)
	if err != nil {
		return nil, err
	}
	pool := x509.NewCertPool()
	if !pool.AppendCertsFromPEM(cert) {
		return nil, fmt.Errorf("invalid %s certificate pool", name)
	}
	return pool, nil
}

func run(ctx context.Context, args []string) error {
	if len(args) == 0 {
		return errors.New("usage: komari-network-probe {run|gateway|validate-path} [options]")
	}
	flags := flag.NewFlagSet(args[0], flag.ContinueOnError)
	if args[0] == "validate-path" {
		source := flags.String("source", "", "local public IP")
		iface := flags.String("interface", "", "public interface")
		dest := flags.String("destination", "", "peer public IP")
		port := flags.Uint("port", 443, "TCP destination port")
		if err := flags.Parse(args[1:]); err != nil {
			return err
		}
		if flags.NArg() != 0 || *port == 0 || *port > 65535 {
			return errors.New("invalid path arguments")
		}
		from, _ := netip.ParseAddr(*source)
		to, _ := netip.ParseAddr(*dest)
		guard := pathGuard{source: from, iface: *iface}
		ctx, cancel := context.WithTimeout(ctx, 4*time.Second)
		defer cancel()
		identity, err := guard.verify(ctx, to, 0, uint16(*port))
		if encErr := json.NewEncoder(os.Stdout).Encode(identity); encErr != nil {
			return encErr
		}
		return err
	}
	if args[0] != "run" && args[0] != "gateway" {
		return errors.New("unknown operation")
	}
	file := flags.String("config", "", "path to configuration JSON")
	if err := flags.Parse(args[1:]); err != nil {
		return err
	}
	if flags.NArg() != 0 || *file == "" {
		return errors.New("provide --config and no positional arguments")
	}
	body, err := readBounded(*file)
	if err != nil {
		return err
	}
	if args[0] == "gateway" {
		var cfg gatewayConfig
		if err := decodeJSON(body, &cfg); err != nil {
			return err
		}
		return runGateway(ctx, cfg)
	}
	var cfg probeConfig
	if err := decodeJSON(body, &cfg); err != nil {
		return err
	}
	return runProbe(ctx, cfg)
}

func main() {
	ctx, cancel := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
	defer cancel()
	if err := run(ctx, os.Args[1:]); err != nil && !errors.Is(err, context.Canceled) {
		log.Fatal(err)
	}
}

func ed25519Credential[T ed25519.PrivateKey | ed25519.PublicKey](name string, private bool) (T, error) {
	body, err := credential(name)
	if err != nil {
		return nil, err
	}
	key, err := keyFromPEM(body, private)
	if err != nil {
		return nil, fmt.Errorf("invalid %s key", name)
	}
	result, ok := key.(T)
	if !ok {
		return nil, fmt.Errorf("%s must use Ed25519", name)
	}
	return result, nil
}
