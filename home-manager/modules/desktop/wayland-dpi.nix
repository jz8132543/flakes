# Source: github/oxalica
# Output scaling belongs to the compositor's saved per-monitor configuration.
# https://blog.lilydjwg.me/2022/2/2/wayfire-migration-4-not-so-high-dpi.216078.html
{
  lib,
  config,
  pkgs,
  ...
}:
let
  inherit (lib)
    mkOption
    mkDefault
    mkIf
    types
    ;
  cfg = config.wayland.dpi;
  default = 96;
in
{
  options = {
    wayland.dpi = mkOption {
      type = types.ints.positive;
      inherit default;
      example = 120;
      description = ''
        Force overriding DPI for programs to avoid bitmap scaling in compositor.
      '';
    };
  };

  config = mkIf (cfg != default) {
    dconf.enable = mkDefault true;
    # GNOME's uint scaling-factor cannot represent fractional output scales.
    xresources.properties."Xft.dpi" = cfg;
    systemd.user.services.load-xresources = {
      Unit = {
        Description = "Load X resources into the Wayland Xwayland server";
        After = [ "umbriel.service" ];
        PartOf = [ "graphical-session.target" ];
      };
      Service = {
        Type = "oneshot";
        ExecStart = pkgs.writeShellScript "load-xresources-if-x11" ''
          if [ -z "''${DISPLAY:-}" ]; then
            exit 0
          fi
          exec ${pkgs.xorg.xrdb}/bin/xrdb -merge ${config.xresources.path}
        '';
        RemainAfterExit = true;
      };
      Install.WantedBy = [ "graphical-session.target" ];
    };
    home.sessionVariables = {
      GDK_BACKEND = "wayland";
      CLUTTER_BACKEND = "wayland";
      # Let Qt select its backend; older vendor builds may only contain xcb.
      QT_AUTO_SCREEN_SCALE_FACTOR = "1"; # Qt 5.6-5.13
      QT_ENABLE_HIGHDPI_SCALING = "1"; # Qt 5.14+
      # QT_WAYLAND_DISABLE_WINDOWDECORATION = "1";
      # MOZ_ENABLE_WAYLAND = "1";
      # MOZ_USE_XINPUT2 = "1";
      # QT_WAYLAND_FORCE_DPI = cfg;
      SDL_VIDEODRIVER = "wayland";
      # QT_STYLE_OVERRIDE = lib.mkDefault "gtk";
      _JAVA_AWT_WM_NONREPARENTING = "1";
      # XCURSOR_SIZE = 36 * cfg / default;
      # QT_SCALE_FACTOR = cfg * 1.0 / default;
    };
  };
}
