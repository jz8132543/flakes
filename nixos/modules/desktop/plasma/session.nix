{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.home-manager.users.tippy.programs.plasma.workspace) wallpaper;
  greeterSettings = (pkgs.formats.ini { }).generate "theme.conf.user" {
    General = {
      type = "image";
      background = wallpaper;
    };
  };
  stateFiles = [
    ".config/kactivitymanagerdrc"
    ".config/plasma-org.kde.plasma.desktop-appletsrc"
    ".config/plasmashellrc"
  ];
  storage = config.environment.persistence.main.persistentStoragePath;
  user = config.users.users.tippy;
  isArx8 = config.networking.hostName == "arx8";
in
{
  services.desktopManager.plasma6.enable = true;
  i18n.inputMethod.type = "fcitx5";
  services.displayManager.sddm.theme = toString (
    pkgs.runCommand "sddm-breeze-scarlet-tree" { } ''
      test -s ${wallpaper}
      mkdir -p "$out"
      ln -s ${pkgs.kdePackages.plasma-desktop}/share/sddm/themes/breeze/* "$out/"
      ln -s ${greeterSettings} "$out/theme.conf.user"
    ''
  );

  qt.platformTheme = "kde";
  environment.systemPackages = [
    inputs.better-blur-dx.packages.${pkgs.stdenv.hostPlatform.system}.default
  ];
  systemd.user.units."plasma-plasmashell.service" = lib.mkIf isArx8 {
    overrideStrategy = "asDropin";
    text = ''
      [Service]
      Environment=QSG_RHI_BACKEND=vulkan
      UnsetEnvironment=__GL_SYNC_TO_VBLANK
    '';
  };
  services.geoclue2.appConfig."org.kde.plasmashell" = {
    isAllowed = true;
    isSystem = true;
  };

  xdg.portal.config = {
    common = {
      default = [ "kde" ];
      # KDE has no Lockdown implementation. Avoid falling back to GTK.
      "org.freedesktop.impl.portal.Lockdown" = [ "none" ];
    };
    plasma = {
      default = [ "kde" ];
    };
  };

  # KConfig cannot write through dangling symlinks on first login.
  environment.persistence.main.users.tippy.files = map (file: {
    inherit file;
    method = "symlink";
  }) stateFiles;
  systemd.tmpfiles.rules = map (
    file: "f ${storage}${user.home}/${file} 0600 ${user.name} ${user.group} -"
  ) stateFiles;
}
