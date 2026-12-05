{
  inputs,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  officialModule = import "${inputs.caelestia-kde}/modules/home-manager.nix" {
    inputs = inputs.caelestia-kde.inputs // {
      caelestia-cli-src = pkgs.applyPatches {
        name = "caelestia-cli-fixed-version";
        src = inputs.caelestia-kde.inputs.caelestia-cli-src;
        patches = [ ../../../pkgs/caelestia-cli-static-version.patch ];
      };
    };
  };
in
{
  imports = [ officialModule ];

  config = lib.mkIf (osConfig.desktop.caelestia.enable or false) {
    programs.caelestia = {
      enable = true;
      extraPackages = [
        pkgs.python3
        pkgs.kdePackages.qttools
      ];
      dotfiles = {
        fish = false;
        starship = false;
      };
    };

    programs.plasma = {
      panels = [ ];
      workspace = {
        wallpaper = "${pkgs.kdePackages.plasma-workspace-wallpapers}/share/wallpapers/Path/contents/images/2560x1600.jpg";
        wallpaperFillMode = "preserveAspectCrop";
      };
      input.touchpads = [
        {
          name = "SYNA2BA6:00 06CB:CEFE Touchpad";
          vendorId = "06cb";
          productId = "cefe";
          naturalScroll = true;
        }
      ];
      configFile.kwinrc."Wayland".InputMethod =
        "${osConfig.i18n.inputMethod.package}/share/applications/org.fcitx.Fcitx5.desktop";
    };
  };
}
