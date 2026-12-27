package main

import (
	"bytes"
	"encoding/json"
	"io"
	"net"
	"testing"
	"time"
)

func TestManualResultsEncodeEmptySamplesAsArray(t *testing.T) {
	encoded, err := json.Marshal(resultRequest(job{ID: 5}, measurement{Status: "unavailable"}))
	if err != nil {
		t.Fatal(err)
	}
	if string(encoded) == "null" || !bytes.Contains(encoded, []byte(`"samples":[]`)) {
		t.Fatalf("empty sample field must be an array: %s", encoded)
	}
}

func TestCompleteBenchmarkServerUsesFixedPayload(t *testing.T) {
	server, client := net.Pipe()
	defer server.Close()
	defer client.Close()
	done := make(chan error, 1)
	go func() { done <- completeBenchmarkServer(server, benchmarkSize) }()

	_ = client.SetDeadline(time.Now().Add(5 * time.Second))
	b, err := benchmarkTransfer(client)
	if err != nil || b.Bytes != benchmarkSize || b.UploadUS < 1 || b.DownloadUS < 1 || b.Timing != "ack-v1" {
		t.Fatalf("transfer: %+v, %v", b, err)
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}

func TestBenchmarkRequiresReceiverConfirmation(t *testing.T) {
	for _, ack := range []string{"ACK1", "\x00\x00\x00\x00", "ACK"} {
		server, client := net.Pipe()
		_ = client.SetDeadline(time.Now().Add(5 * time.Second))
		go func() {
			defer server.Close()
			if _, err := io.CopyN(io.Discard, server, benchmarkSize); err != nil {
				return
			}
			time.Sleep(20 * time.Millisecond)
			_, _ = io.WriteString(server, ack)
			if ack == "ACK1" && readBenchmarkFrame(server, "GET1") == nil {
				_ = writeBenchmarkPayload(server)
			}
		}()
		b, err := benchmarkTransfer(client)
		_ = client.Close()
		if ack == "ACK1" && (err != nil || b.UploadUS < 20000) || ack != "ACK1" && err == nil {
			t.Fatalf("confirmation %q: %+v, %v", ack, b, err)
		}
	}
}
