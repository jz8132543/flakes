{
  buildNpmPackage,
  fetchFromGitHub,
  fetchurl,
  lib,
  makeWrapper,
  nodejs_24,
}:
buildNpmPackage {
  pname = "pi-web";
  version = "0.25.0";

  src = fetchFromGitHub {
    owner = "agegr";
    repo = "pi-web";
    rev = "v0.25.0";
    hash = "sha256-FNQJ5jzufoQy4IoGvX9rpvuAcBleyFPf4W0tJeXjN7c=";
  };

  npmDepsHash = "sha256-CUKiuV1HqNGasIG0PjqjN0VCgPT8LcVGOXRR9sq2lu0=";
  nodejs = nodejs_24;
  dontNpmBuild = true;

  nativeBuildInputs = [ makeWrapper ];

  postPatch = ''
    tar -xzf ${
      fetchurl {
        url = "https://registry.npmjs.org/@agegr/pi-web/-/pi-web-0.25.0.tgz";
        hash = "sha256-ANd4nej5ok5wWDTQoHqTzKM1k0xlGljJZm7eCHlrsiQ=";
      }
    } package/.next
    cp -R package/.next ./.next
    rm -rf package
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/lib/pi-web" "$out/bin"
    cp -R . "$out/lib/pi-web/"
    makeWrapper ${nodejs_24}/bin/node "$out/bin/pi-web" \
      --add-flags "$out/lib/pi-web/bin/pi-web.js" \
      --set PI_WEB_SKIP_VERSION_CHECK 1
    runHook postInstall
  '';

  meta = {
    description = "Local browser UI for the Pi coding agent";
    homepage = "https://github.com/agegr/pi-web";
    license = lib.licenses.mit;
    mainProgram = "pi-web";
    platforms = lib.platforms.linux;
  };
}
