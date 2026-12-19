{
  self,
  inputs,
  lib,
  projectLib,
  ...
}:
let
  hmModules = projectLib.rake ../home-manager/modules;
  sharedModules = hmModules.base.all ++ hmModules.services.all ++ [ { lib.self = projectLib; } ];
  extraSpecialArgs = {
    inputs = removeAttrs inputs [ "self" ];
    inherit hmModules;
  };

  pkgs = import inputs.nixpkgs {
    system = "x86_64-linux";
    config.allowUnfree = true;
    overlays = import ../lib/overlays.nix { inherit inputs lib self; };
  };
  portRegistry = import ../nixos/modules/base/module/misc/ports.nix {
    inherit lib;
    config = { };
  };

  standalone =
    name: hostModules:
    inputs.home-manager.lib.homeManagerConfiguration {
      inherit pkgs extraSpecialArgs;
      modules =
        sharedModules
        ++ hmModules.tippy.all
        ++ hostModules
        ++ [
          {
            home = {
              username = "tippy";
              homeDirectory = "/home/tippy";
              activation.enableLinger = inputs.home-manager.lib.hm.dag.entryAfter [ "writeBoundary" ] ''
                ${pkgs.systemd}/bin/loginctl enable-linger $(whoami)
              '';
            };
            nix.package = pkgs.lix;
            targets.genericLinux.enable = true;

            # Standalone homes have no enclosing NixOS configuration.
            _module.args.osConfig = {
              networking = rec {
                hostName = name;
                domain = "dora.im";
                fqdn = "${hostName}.${domain}";
              };
              environment.domains = [ ];
              environment.global-persistence.enable = false;
              sops-file.get = file: "${self}/secrets/${file}";
              inherit (portRegistry.config) ports;
              inherit pkgs;
            };
          }
        ];
    };
in
{
  passthru = { inherit hmModules; };
  _module.args.homeManagerProfile = { inherit sharedModules extraSpecialArgs; };
  flake.homeConfigurations = {
    "tippy@localhost" = standalone "localhost" [ ];
    "tippy@shg0" = standalone "shg0" [ ../home-manager/hosts/shg0.nix ];
  };
}
