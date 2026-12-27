{ fra0Pkgs, ... }:
let
  pkgs = fra0Pkgs;
  python = pkgs.python3.withPackages (ps: [ ps.dnslib ]);
in
{
  atc-cdn-dns =
    pkgs.runCommand "atc-cdn-dns"
      {
        nativeBuildInputs = [
          python
          pkgs.coredns
        ];
        ATC_TEST_SOURCE = ../atc-steering.py;
        ATC_STEERING_SOURCE = ../../nixos/modules/services/atc/steering.py;
      }
      ''
        mkdir -p "$TMPDIR/source/tests" "$TMPDIR/source/nixos/modules/services/atc"
        cp "$ATC_TEST_SOURCE" "$TMPDIR/source/tests/atc-steering.py"
        cp "$ATC_STEERING_SOURCE" "$TMPDIR/source/nixos/modules/services/atc/steering.py"
        export ATC_TEST_COREDNS="$(command -v coredns)"
        python3 -B "$TMPDIR/source/tests/atc-steering.py"
        touch "$out"
      '';
}
