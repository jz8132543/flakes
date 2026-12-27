{
  lib,
  buildGoModule,
  fetchFromGitHub,
}:
buildGoModule {
  pname = "aster-core";
  version = "0-unstable-2026-12-25";
  src = fetchFromGitHub {
    owner = "Miku0139oao";
    repo = "aster-core";
    rev = "c3ef9f8dc87b747adf8a5626a05647d212256fc2";
    hash = "sha256-qwNbmh1hk5NLDFalsWbQMmCM2IuBA4I04d4f32UR3lc=";
  };
  vendorHash = "sha256-shovHT/QrHusloR8SwbvAnDDsrCWlzWGJqQjPguAXwo=";
  env.CGO_ENABLED = "0";
  subPackages = [ "." ];
  tags = [ "with_gvisor" ];
  ldflags = [
    "-s"
    "-w"
    "-X github.com/Miku0139oao/aster-core/constant.Version=alpha-c3ef9f8"
  ];
  checkPhase = ''
    runHook preCheck
    go test -tags with_gvisor ./transport/tsubasa
    go test -tags with_gvisor ./adapter ./common/convert -run Tsubasa
    runHook postCheck
  '';
  meta = {
    description = "Mihomo-based proxy core with Tsubasa v2 support";
    homepage = "https://github.com/Miku0139oao/aster-core";
    license = lib.licenses.gpl3Only;
    mainProgram = "aster-core";
  };
}
