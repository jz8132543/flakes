{
  lib,
  fetchurl,
  stdenv,
}:
stdenv.mkDerivation {
  pname = "komari";
  version = "1.7.0";

  src = fetchurl {
    url = "https://github.com/komari-monitor/komari/releases/download/1.7.0/komari-linux-amd64";
    hash = "sha256-htKViNksA0bK8s3JDDJfSRLRjWgTpaORCXabOFC/Gk0=";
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
