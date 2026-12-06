{
  lib,
  stdenvNoCC,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  makeWrapper,
  zlib,
  libxcrypt,
}:
stdenvNoCC.mkDerivation {
  pname = "strata-terminal";
  version = "0.1.75.2";
  src = fetchurl {
    url = "https://github.com/Niko1221/Strata/releases/download/v0.2.28/strata-control-0.1.75.2-linux-x86_64.tar.gz";
    hash = "sha256-9kLAlmTW/E+4z+pZfZM1N8XPwGJqxBCIGzbxOZrkmYs=";
  };
  nativeBuildInputs = [
    autoPatchelfHook
    makeWrapper
  ];
  buildInputs = [
    libxcrypt
    stdenv.cc.cc.lib
    zlib
  ];
  sourceRoot = "source";
  unpackPhase = ''
    runHook preUnpack
    mkdir source
    tar -xf "$src" -C source
    runHook postUnpack
  '';
  installPhase = ''
    runHook preInstall
    mkdir -p $out/bin $out/share/strata
    cp -a BUNDLE.json VERSION bin python data setup.py strata.py strata_cli strata_control serve tools ref metal $out/share/strata/
    chmod -R u+w $out/share/strata
    makeWrapper $out/share/strata/bin/strata $out/bin/strata
    runHook postInstall
  '';
  autoPatchelfIgnoreMissingDeps = [ "libcrypt.so.1" ];
  meta = {
    description = "Official Strata 0.2.28 control runtime for Qwen4 Ultra";
    homepage = "https://github.com/Niko1221/Strata";
    license = lib.licenses.mit;
    platforms = [ "x86_64-linux" ];
    mainProgram = "strata";
  };
}
