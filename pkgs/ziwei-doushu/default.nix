{
  buildNpmPackage,
  fetchFromGitHub,
  lib,
  nodejs_22,
}:
buildNpmPackage {
  pname = "ziwei-doushu";
  version = "0.1.0-20261204";

  src = fetchFromGitHub {
    owner = "Renhuai123";
    repo = "ziwei-doushu";
    rev = "daa918b589b199d695e5eb593ee5dfd77869b00a";
    hash = "sha256-2stO8qQmZksrRs4qyxBHGXHoGBfMEJUHDnBkcv8JSF0=";
  };

  npmDepsHash = "sha256-xTBd7+hm0Quv1krYJB/Cg/lDbZdj4Awx2MaQWdanQH4=";
  nodejs = nodejs_22;
  npmBuildScript = "build";

  postBuild = ''
    mkdir -p .next/cache
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/app"
    cp -R . "$out/app/"
    runHook postInstall
  '';

  meta = {
    description = "Local build of the Zi Wei Dou Shu charting demo";
    homepage = "https://github.com/Renhuai123/ziwei-doushu";
    license = lib.licenses.mit;
    mainProgram = "next";
    platforms = lib.platforms.linux;
  };
}
