{
  config,
  self,
  inputs,
  lib,
  wineAudioHome,
  ...
}:
let
  fra0Pkgs = config.flake.nixosConfigurations.fra0.pkgs;
  checksFor =
    paths:
    lib.foldr lib.recursiveUpdate { } (
      map (
        path:
        import path {
          inherit
            config
            self
            inputs
            lib
            wineAudioHome
            fra0Pkgs
            ;
        }
      ) paths
    );
in
{
  flake.checks = lib.foldr lib.recursiveUpdate { } [
    config.flake.hydraJobs
    {
      x86_64-linux = checksFor [
        ../tests/checks/system.nix
        ../tests/checks/applications.nix
        ../tests/checks/desktop.nix
        ../tests/checks/proxy.nix
        ../tests/checks/pingap.nix
        ../tests/checks/cdn-dns.nix
        ../tests/checks/cdn-haproxy.nix
        ../tests/checks/project-secrets.nix
        ../tests/checks/ai-local.nix
      ];
    }
    {
      ${fra0Pkgs.stdenv.hostPlatform.system} = checksFor [
        ../tests/checks/services.nix
        ../tests/checks/networking.nix
        ../tests/checks/ai-gateway.nix
        ../tests/checks/dsh.nix
        ../tests/checks/magpie.nix
      ];
    }
  ];
}
