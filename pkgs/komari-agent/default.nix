{
  lib,
  fetchurl,
  stdenv,
}:
stdenv.mkDerivation {
  pname = "komari-agent";
  version = "1.6.20";

  src = fetchurl {
    url = "https://github.com/komari-monitor/komari-agent/releases/download/1.6.20/komari-agent-linux-amd64";
    hash = "sha256-jt2UjMmRGaklvTtp0xU1NXp/dsFewnfKvmvQsWaLAfo=";
  };

  dontUnpack = true;
  installPhase = ''
    install -D -m755 "$src" "$out/bin/komari-agent"
  '';

  meta = {
    description = "Lightweight Komari monitoring agent";
    homepage = "https://github.com/komari-monitor/komari-agent";
    license = lib.licenses.mit;
    mainProgram = "komari-agent";
    platforms = [ "x86_64-linux" ];
  };
}
