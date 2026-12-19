// Socket-activated TCP dialer. Only the winning connection sees application data.
package main

import (
	"context"
	"io"
	"log"
	"net"
	"os"
	"strings"
	"time"
)

func race(addresses []string, port string, sources []net.IP) *net.TCPConn {
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	results := make(chan *net.TCPConn)
	pending := 0
	for _, address := range addresses {
		ip := net.ParseIP(address)
		if ip == nil {
			continue
		}
		local := sources
		if ip.To4() != nil || len(local) == 0 {
			local = []net.IP{nil}
		}
		for _, source := range local {
			pending++
			go func() {
				d := net.Dialer{LocalAddr: &net.TCPAddr{IP: source}}
				d.SetMultipathTCP(false)
				conn, err := d.DialContext(ctx, "tcp", net.JoinHostPort(address, port))
				var tcp *net.TCPConn
				if err == nil {
					tcp = conn.(*net.TCPConn)
				}
				select {
				case results <- tcp:
				case <-ctx.Done():
					if tcp != nil {
						tcp.Close()
					}
				}
			}()
		}
	}
	for range pending {
		select {
		case winner := <-results:
			if winner != nil {
				return winner
			}
		case <-ctx.Done():
			return nil
		}
	}
	return nil
}

func forward(client *net.UnixConn, sources []net.IP) {
	defer client.Close()
	addresses, err := os.ReadFile(os.Args[1])
	if err != nil {
		log.Print(err)
		return
	}
	server := race(strings.Fields(string(addresses)), os.Args[2], sources)
	if server == nil {
		log.Print("no TCP candidate connected")
		return
	}
	defer server.Close()
	// Preserve half-close for request/response protocols, but bound the drain.
	done := make(chan error, 2)
	go func() {
		_, err := io.Copy(server, client)
		server.CloseWrite()
		done <- err
	}()
	go func() {
		_, err := io.Copy(client, server)
		client.CloseWrite()
		done <- err
	}()
	if <-done == nil {
		select {
		case <-done:
		case <-time.After(30 * time.Second):
		}
	}
}

func main() {
	if len(os.Args) < 3 || os.Getenv("LISTEN_FDS") != "1" {
		log.Fatal("expected one systemd listener, address file, port and optional IPv6 sources")
	}
	var sources []net.IP
	for _, s := range os.Args[3:] {
		ip := net.ParseIP(s)
		if ip == nil || ip.To4() != nil {
			log.Fatal("invalid IPv6 source")
		}
		sources = append(sources, ip)
	}
	file := os.NewFile(3, "systemd")
	listener, err := net.FileListener(file)
	file.Close()
	if err != nil {
		log.Fatal(err)
	}
	for {
		client, err := listener.Accept()
		if err != nil {
			log.Fatal(err)
		}
		go forward(client.(*net.UnixConn), sources)
	}
}
