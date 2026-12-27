{
  fetchurl,
  lib,
  stdenvNoCC,
}:

stdenvNoCC.mkDerivation {
  pname = "pi-goal";
  version = "0.1.7";

  src = fetchurl {
    url = "https://registry.npmjs.org/pi-goal/-/pi-goal-0.1.7.tgz";
    hash = "sha256-143ZfG3y4d1TwxCqwwtHE7jYCVD9d6tte+54MJKbcdE=";
  };

  dontUnpack = true;
  dontBuild = true;

  installPhase = ''
    mkdir -p "$out"
    tar -xzf "$src" --strip-components=1 -C "$out"
  '';

  meta = {
    description = "Persistent autonomous goals for Pi coding agent";
    homepage = "https://github.com/Michaelliv/pi-goal";
    license = lib.licenses.mit;
    platforms = lib.platforms.all;
  };
}
