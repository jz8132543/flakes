package main

import "testing"

func TestTaskCertificatesRejectInvalidBundle(t *testing.T) {
	for _, bundle := range [][]byte{nil, []byte("not a certificate"), []byte("-----BEGIN CERTIFICATE-----\nAA==\n-----END CERTIFICATE-----\n")} {
		if _, _, err := taskCertificates(bundle); err == nil {
			t.Fatalf("taskCertificates(%q) unexpectedly succeeded", bundle)
		}
	}
}

func TestProbeIDFromCertificateCommonName(t *testing.T) {
	if id, ok := probeIDFromCommonName("fra0probe-probe"); !ok || id != "fra0probe" {
		t.Fatalf("probe ID mapping = %q, %v", id, ok)
	}
	for _, invalid := range []string{"fra0probe", "-probe", "bad/id-probe", "a very long probe name-probe"} {
		if id, ok := probeIDFromCommonName(invalid); ok {
			t.Fatalf("accepted common name %q as %q", invalid, id)
		}
	}
}
