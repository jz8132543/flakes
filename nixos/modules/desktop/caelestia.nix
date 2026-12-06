{
  config,
  lib,
  pkgs,
  ...
}:
let
  enabled = config.desktop.defaultSession == "hyprland";
in
{
  options.desktop.caelestia.enable = lib.mkEnableOption "the Caelestia Hyprland desktop";

  config = lib.mkIf (enabled && config.desktop.caelestia.enable) {
    desktop.inputMethod.framework = "fcitx5";
    i18n.inputMethod.fcitx5.waylandFrontend = true;

    programs.hyprland = {
      enable = true;
      withUWSM = true;
    };
    programs.uwsm.enable = true;

    security.polkit.enable = true;
    services.gnome.gnome-keyring.enable = true;
    programs.dconf.enable = true;

    environment.systemPackages = with pkgs; [
      brightnessctl
      cliphist
      ddcutil
      fastfetch
      fish
      foot
      gammastep
      geoclue2
      grim
      hyprpicker
      jq
      lm_sensors
      networkmanagerapplet
      ripgrep
      slurp
      swappy
      thunar
      trash-cli
      wl-clipboard
      ydotool
      xdg-user-dirs
    ];

    environment.sessionVariables.XDG_CURRENT_DESKTOP = "Hyprland";
    services.gvfs.enable = true;
    services.geoclue2.enable = true;
    services.tumbler.enable = true;
    programs.thunar.enable = true;
  };

}
