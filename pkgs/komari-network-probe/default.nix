{
  lib,
  buildGoModule,
}:
buildGoModule {
  pname = "komari-network-probe";
  version = "0.2.0";
  src = ./.;
  vendorHash = "sha256-0Qxw+MUYVgzgWB8vi3HBYtVXSq/btfh4ZfV/m1chNrA=";

  subPackages = [ "." ];

  meta = {
    description = "Public-path Komari network measurement probe";
    license = lib.licenses.mit;
    mainProgram = "komari-network-probe";
    platforms = lib.platforms.linux;
  };
}
