{
  lib,
  fetchurl,
  stdenv,
}:
stdenv.mkDerivation {
  pname = "komari-agent";
  version = "1.7.0";

  src = fetchurl {
    url = "https://github.com/komari-monitor/komari-agent/releases/download/1.7.0/komari-agent-linux-amd64";
    hash = "sha256-4w63l/AsWFC2ugTXkuQFzl+0uhKosPs9i657ce2YIYc=";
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
