{ config, lib, ... }:
let
  cfg = config.environment.desktop;
in
{
  options.environment.desktop = {
    dpi = lib.mkOption {
      type = lib.types.ints.positive;
      default = 96;
      description = "Logical desktop DPI used by X11 and legacy desktop applications.";
    };
  };

  # Importing the desktop module group opts its managed users into desktop settings.
  config = {
    environment.variables.WPS_QT_SCALE_FACTOR = builtins.toJSON (cfg.dpi / 96.0);
    home-manager.users.tippy.wayland.dpi = cfg.dpi;
    home-manager.sharedModules = [
      ({ hmModules, ... }: { imports = hmModules.desktop.all; })
    ];
  };
}
