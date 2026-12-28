{
  self,
  inputs,
  lib,
  getSystem,
  projectLib,
  homeManagerProfile,
  ...
}:
let
  # Only registered hosts are exported. Several other directories are historical.
  hostDefinitions = {
    arx8 = "x86_64-linux";
    cu = "x86_64-linux";
    fra0 = "x86_64-linux";
    fra1 = "x86_64-linux";
    hkg0 = "x86_64-linux";
    hkg5 = "x86_64-linux";
    lax0 = "x86_64-linux";
    sjc0 = "x86_64-linux";
    sjc1 = "x86_64-linux";
    sjc2 = "x86_64-linux";
    surface = "x86_64-linux";
    tyo0 = "x86_64-linux";
    tyo1 = "x86_64-linux";
  };

  discovered = projectLib.rake ../nixos/modules;
  nixosModules = discovered // {
    services = (builtins.removeAttrs discovered.services [ "restic" ]) // {
      rustic = discovered.services.restic;
      # These entry points expose role modules instead of recursive import lists.
      rustdesk = lib.genAttrs [ "default" "relay" "server" ] (
        role: import ../nixos/modules/services/rustdesk/${role}.nix
      );
    };
  };

  commonModules = nixosModules.base.all ++ [
    nixosModules.services.haproxy
    inputs.home-manager.nixosModules.home-manager
    inputs.nur.modules.nixos.default
    {
      lib.self = self.lib;
      system.configurationRevision = self.rev or null;
      home-manager = {
        inherit (homeManagerProfile) sharedModules extraSpecialArgs;
        useGlobalPkgs = true;
        useUserPackages = true;
        # WPS Office already creates files ending in .backup.
        backupFileExtension = "hm-backup";
        overwriteBackup = true;
      };
    }
  ];

  cdn = import ../nixos/modules/services/cdn/settings.nix { inherit lib; };
  hostModules = lib.mapAttrs (
    name: system:
    [
      ../nixos/hosts/${name}
      ({ lib, ... }: {
        networking.hostName = lib.mkDefault name;
        nixpkgs.hostPlatform = system;
        deployment.sshOptions = lib.optionals (lib.elem name cdn.prepared) [
          "-oStrictHostKeyChecking=no"
          "-oUserKnownHostsFile=/dev/null"
          "-oGlobalKnownHostsFile=/dev/null"
        ];
      })
    ]
    # Keep the old Pingap graph available for rollback, but use the new
    # dedicated HAProxy graph whenever a host is explicitly prepared.
    ++ (
      if lib.elem name cdn.prepared then
        [
          (
            if name == cdn.control then nixosModules.services.cdn.control else nixosModules.services.cdn.service
          )
        ]
      else
        lib.optionals (name == cdn.control) nixosModules.services.atc.all
    )
  ) hostDefinitions;
in
{
  options.flake = {
    hostNames = lib.mkOption { type = lib.types.listOf lib.types.str; };
    colmenaModules = lib.mkOption {
      type = lib.types.lazyAttrsOf (lib.types.listOf lib.types.raw);
    };
  };

  config = {
    passthru = { inherit nixosModules; };
    flake = {
      hostNames = lib.attrNames hostDefinitions;
      cdnTerraformData = cdn.tfExport;
      # Colmena adds deploymentOptions itself. Keep the same module order in both paths.
      colmenaModules = lib.mapAttrs (_: modules: commonModules ++ modules) hostModules;
      nixosConfigurations = lib.mapAttrs (
        _: modules:
        inputs.nixpkgs.lib.nixosSystem {
          specialArgs = {
            inherit
              inputs
              self
              nixosModules
              getSystem
              ;
          };
          modules = commonModules ++ [ inputs.colmena.nixosModules.deploymentOptions ] ++ modules;
        }
      ) hostModules;
    };
  };
}
