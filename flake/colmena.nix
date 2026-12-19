{
  self,
  config,
  inputs,
  lib,
  ...
}:
{
  flake.colmena = {
    meta = {
      description = "my personal machines";
      nixpkgs = import inputs.nixpkgs { localSystem.system = "x86_64-linux"; };
      specialArgs = {
        inherit inputs self;
        inherit (config.passthru) nixosModules;
      };
    };
  }
  // lib.mapAttrs (_: modules: { imports = modules; }) config.flake.colmenaModules;

  flake.colmenaHive = inputs.colmena.lib.makeHive self.colmena;
}
