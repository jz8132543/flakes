{
  config,
  inputs,
  lib,
  ...
}:
let
  cfg = config.desktop.caelestia;
in
{
  imports = [ inputs.caelestia-kde.nixosModules.caelestia ];

  options.desktop.caelestia.enable = lib.mkEnableOption "the Caelestia KDE Plasma desktop";

  config = lib.mkIf cfg.enable {
    desktop.inputMethod.framework = "fcitx5";
    i18n.inputMethod.fcitx5.waylandFrontend = true;
    home-manager.backupFileExtension = "hm-backup";

    assertions = [
      {
        assertion = config.services.desktopManager.plasma6.enable;
        message = "desktop.caelestia.enable requires KDE Plasma 6.";
      }
    ];

    services.caelestia.workspaceTracker.enable = true;
  };
}
