{
  inputs,
  lib,
  self,
  ...
}:
let
  packages = import ../../../lib/overlays.nix { inherit inputs lib self; };
in
{
  nixpkgs = {
    config = {
      allowUnfree = true;
      allowBroken = true;
      nvidia.acceptLicense = true;
      binary-caches-parallel-connections = 16;
      allowUnfreePackages = [
        "terraform"
        "vscode"
      ];
    };
    overlays = packages;
  };
}
