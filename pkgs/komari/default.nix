{
  lib,
  fetchurl,
  stdenv,
}:
stdenv.mkDerivation {
  pname = "komari";
  version = "1.6.2";

  src = fetchurl {
    url = "https://github.com/komari-monitor/komari/releases/download/1.6.2/komari-linux-amd64";
    hash = "sha256-2rGgDdJz/HQXleGKL99P4bOwV0eBEJEQhKu+aSmCm7I=";
  };

  dontUnpack = true;
  installPhase = ''
    install -D -m755 "$src" "$out/bin/komari"
  '';

  meta = {
    description = "Self-hosted server monitoring platform";
    homepage = "https://github.com/komari-monitor/komari";
    license = lib.licenses.mit;
    mainProgram = "komari";
    platforms = [ "x86_64-linux" ];
  };
}
