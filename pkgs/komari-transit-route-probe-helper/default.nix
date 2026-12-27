{
  fetchurl,
  stdenvNoCC,
}:
let
  helper = fetchurl {
    url = "https://github.com/yyy622hhh/komari-theme-transit/releases/download/v1.4.5/transit-route-probe-helper.sh";
    hash = "sha256-3HgAcWfv4Y4GUgJPWhh6qllezxAt/0xLgt+OVPHvQkk=";
  };
  collector = fetchurl {
    url = "https://github.com/yyy622hhh/komari-theme-transit/releases/download/v1.4.5/transit-collect-return-route.sh";
    hash = "sha256-ZSIPCMwY6zqF71l/tXyIXV55hk0ZZeJ5b+tMko1inZ0=";
  };
in
stdenvNoCC.mkDerivation {
  pname = "komari-transit-route-probe-helper";
  version = "1.4.5";
  dontUnpack = true;

  installPhase = ''
    install -Dm755 ${helper} "$out/libexec/transit-route-probe/helper.sh"
    install -Dm755 ${collector} "$out/libexec/transit-route-probe/collect-return-route.sh"
  '';
}
