{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.desktop.plasma;
  greeterSettings = (pkgs.formats.ini { }).generate "theme.conf.user" {
    General = {
      type = "image";
      background = cfg.wallpaper;
    };
  };
  greeterTheme = pkgs.runCommand "sddm-breeze-scarlet-tree" { } ''
    mkdir -p "$out"
    ln -s ${pkgs.kdePackages.plasma-desktop}/share/sddm/themes/breeze/* "$out/"
    ln -s ${greeterSettings} "$out/theme.conf.user"
  '';
  stateFiles = [
    ".config/kactivitymanagerdrc"
    ".config/plasma-org.kde.plasma.desktop-appletsrc"
    ".config/plasmashellrc"
  ];
  storage = config.environment.persistence.main.persistentStoragePath;
  user = config.users.users.tippy;
in
{
  options.desktop.plasma.wallpaper = lib.mkOption {
    type = lib.types.path;
    default = "${pkgs.kdePackages.plasma-workspace-wallpapers}/share/wallpapers/ScarletTree/contents/images/5120x2880.png";
    description = "Image shared by the Plasma workspace and the Breeze SDDM greeter.";
  };

  config = lib.mkMerge [
    { services.desktopManager.plasma6.enable = config.desktop.defaultSession == "plasma"; }
    (lib.mkIf config.services.desktopManager.plasma6.enable {
      environment.systemPackages = [
        inputs.better-blur-dx.packages.${pkgs.stdenv.hostPlatform.system}.default
      ];
      desktop.inputMethod.framework = lib.mkDefault "fcitx5";
      services.geoclue2.appConfig."org.kde.plasmashell" = {
        isAllowed = true;
        isSystem = true;
      };
      qt.platformTheme = "kde";
      xdg.portal = {
        enable = lib.mkDefault true;
        extraPortals = lib.mkForce [
          pkgs.kdePackages.kwallet
          pkgs.kdePackages.xdg-desktop-portal-kde
        ];
        config = {
          common.default = [ "kde" ];
          plasma = {
            default = [ "kde" ];
            "org.freedesktop.impl.portal.FileChooser" = [ "kde" ];
            # kde.portal does not implement Lockdown; prevent fallback to gtk.portal.
            "org.freedesktop.impl.portal.Lockdown" = [ "none" ];
          };
        };
      };
      services.displayManager.sddm.theme = lib.mkIf config.services.displayManager.sddm.enable (
        toString greeterTheme
      );

      # KConfig atomically replaces files, but won't write through a dangling symlink.
      environment.persistence.main.users.tippy.files = map (file: {
        inherit file;
        method = "symlink";
      }) stateFiles;
      systemd.tmpfiles.rules = map (
        file: "f ${storage}${user.home}/${file} 0600 ${user.name} ${user.group} -"
      ) stateFiles;
    })
  ];
}
