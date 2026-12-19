{
  config,
  inputs,
  wineAudioHome,
  ...
}:
{
  koofr-test = import ../koofr-test.nix {
    inherit inputs;
    configurations = config.flake.nixosConfigurations;
    pkgs = config.flake.nixosConfigurations.arx8.pkgs;
  };

  wine-audio-launchers-test = import ../wine-audio-launchers-test.nix {
    inherit (wineAudioHome) pkgs;
    home = wineAudioHome.config;
    arx8Home = config.flake.nixosConfigurations.arx8.config.home-manager.users.tippy;
    bitwigPackage = config.flake.packages.x86_64-linux.bitwig-studio-patched;
  };

  fluxdown-config-test = import ../fluxdown-config-test.nix {
    pkgs = config.flake.nixosConfigurations.arx8.pkgs;
    configurations = config.flake.nixosConfigurations;
  };

  homepage-config-test = import ../homepage-config-test.nix {
    pkgs = config.flake.nixosConfigurations.arx8.pkgs;
    configurations = config.flake.nixosConfigurations;
  };

  bitwig-package-test = import ../bitwig-package-test.nix {
    pkgs = config.flake.nixosConfigurations.arx8.pkgs;
    package = config.flake.packages.x86_64-linux.bitwig-studio-patched;
    hostPackages = config.flake.nixosConfigurations.arx8.config.environment.systemPackages;
  };
}
