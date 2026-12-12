{
  lib,
  stdenvNoCC,
  libarchive,
  jq,
}:
{
  pname,
  version,
  src,
  plasmoidId,
  propagatedUserEnvPkgs,
  meta,
  releasePlasmoid ? false,
}:
stdenvNoCC.mkDerivation {
  inherit
    pname
    version
    src
    propagatedUserEnvPkgs
    ;
  nativeBuildInputs = [
    libarchive
    jq
  ];
  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  installPhase = ''
    runHook preInstall
    dest="$out/share/plasma/plasmoids/${plasmoidId}"
    mkdir -p "$dest"
    # Release plasmoids have metadata at the root; the source archives ship it under <repo>/package/.
    bsdtar -xf "$src" -C "$dest" ${
      lib.optionalString (!releasePlasmoid) "--strip-components 2 '*/package/*'"
    }
    runHook postInstall
  '';
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    dest="$out/share/plasma/plasmoids/${plasmoidId}"
    jq -e --arg id '${plasmoidId}' --arg version "$version" '
      .KPlugin.Id == $id and .KPlugin.Version == $version and .["X-Plasma-API-Minimum-Version"] == "6.0"
    ' "$dest/metadata.json" > /dev/null
    test -s "$dest/contents/ui/main.qml"
    test -s "$dest/contents/config/main.xml"
    runHook postInstallCheck
  '';
  passthru = { inherit plasmoidId; };
  meta = meta // {
    platforms = lib.platforms.linux;
  };
}
