{
  lib,
  stdenvNoCC,
  fetchurl,
}:
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "tsubasa";
  version = "312.25";
  # The release requires Go 1.27.5, newer than the locked toolchain.
  src = fetchurl {
    url = "https://github.com/AFK-in-RL/tsubasa/releases/download/v${finalAttrs.version}/tsubasa-${finalAttrs.version}-linux-amd64.tar.gz";
    hash = "sha256-jQku1l0Gx7DvXZdJvTQ5x1SuhWz79RceaRBpBGW5l38=";
  };
  dontBuild = true;
  dontStrip = true;
  installPhase = ''
    runHook preInstall
    install -Dm755 tsubasa-tun -t "$out/bin"
    install -Dm644 LICENSE NOTICE THIRD-PARTY-LICENSES.txt -t "$out/share/doc/tsubasa"
    runHook postInstall
  '';
  meta = {
    description = "Tsubasa UDP tunnel and stream server";
    homepage = "https://github.com/AFK-in-RL/tsubasa";
    license = lib.licenses.unfreeRedistributable // {
      shortName = "PolyForm-Noncommercial-1.0.0";
      fullName = "PolyForm Noncommercial License 1.0.0";
      url = "https://polyformproject.org/licenses/noncommercial/1.0.0/";
    };
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    mainProgram = "tsubasa-tun";
    platforms = [ "x86_64-linux" ];
  };
})
