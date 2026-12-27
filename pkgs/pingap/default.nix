{
  lib,
  stdenvNoCC,
  fetchurl,
  gnutar,
  gzip,
}:
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "pingap";
  version = "0.18.0";

  src = fetchurl {
    url = "https://github.com/vicanso/pingap/releases/download/v${finalAttrs.version}/pingap-linux-musl-x86-rustls-full.tar.gz";
    hash = "sha256-zYr2AKxEwy8p1Rw9Lm+p9Sams1Q+bxBQZxPhoIFu5rA=";
  };

  nativeBuildInputs = [
    gnutar
    gzip
  ];

  unpackPhase = ''
    tar -xzf "$src"
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 pingap-linux-musl-x86-rustls-full "$out/bin/pingap"
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    "$out/bin/pingap" --version
    runHook postInstallCheck
  '';

  meta = {
    description = "High performance reverse proxy and application gateway";
    homepage = "https://github.com/vicanso/pingap";
    license = lib.licenses.asl20;
    mainProgram = "pingap";
    platforms = [ "x86_64-linux" ];
  };
})
