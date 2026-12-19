{
  lib,
  stdenvNoCC,
  fetchurl,
}:

# Upstream's release binaries are static musl builds, matching console 1.24.0.
# Keep their bytes intact; neither a loader rewrite nor a source patch is needed.
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "cortendesk-server";
  version = "1.5.1";

  src = fetchurl {
    url = "https://github.com/marcpope/cortendesk-server/releases/download/v${finalAttrs.version}/cortendesk-server-v${finalAttrs.version}-linux-amd64.tar.gz";
    hash = "sha256-W4gJHFUIz3KYnUITVcfAxgiRSmT8y8Pq3BMPbFtcgBI=";
  };

  sourceRoot = ".";
  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 hbbs hbbr cortendesk-utils -t "$out/bin"
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    "$out/bin/hbbs" --version | grep -F '${finalAttrs.version}'
    "$out/bin/hbbr" --version | grep -F '${finalAttrs.version}'
    runHook postInstallCheck
  '';

  meta = {
    description = "CortenDesk rendezvous and relay servers for RustDesk clients";
    homepage = "https://github.com/marcpope/cortendesk-server";
    changelog = "https://github.com/marcpope/cortendesk-server/releases/tag/v${finalAttrs.version}";
    license = lib.licenses.agpl3Only;
    platforms = [ "x86_64-linux" ];
    mainProgram = "hbbs";
  };
})
