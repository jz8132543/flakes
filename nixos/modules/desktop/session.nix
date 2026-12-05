{
  config,
  lib,
  pkgs,
  ...
}:
{
  options.desktop = {
    loginManager = lib.mkOption {
      type = lib.types.enum [
        "sddm"
      ];
      default = "sddm";
      description = "Display manager that owns the desktop login seat.";
    };
    defaultSession = lib.mkOption {
      type = lib.types.enum [
        "plasma"
        "umbriel"
        "gnome"
      ];
      default = "plasma";
      description = "Initial desktop session.";
    };
    gnome.enable = lib.mkOption {
      type = lib.types.bool;
      default = config.desktop.defaultSession == "gnome";
      description = "Restore the complete archived GNOME configuration, optionally alongside Umbriel.";
    };
    umbriel.enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Enable the Umbriel compositor and its user configuration.";
    };
    noctalia.enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Enable the archived Noctalia desktop shell.";
    };
  };

  config = {
    services.desktopManager.plasma6.enable = config.desktop.defaultSession == "plasma";
    services.displayManager.sddm.enable = config.desktop.loginManager == "sddm";
    services.displayManager.sddm.wayland.enable = true;
    services.displayManager.sddm.settings.General.DisplayServer = "wayland";
    xdg.portal = {
      enable = true;
      extraPortals = [ pkgs.kdePackages.xdg-desktop-portal-kde ];
      config.plasma = {
        default = [ "kde" ];
        "org.freedesktop.impl.portal.FileChooser" = [ "kde" ];
      };
    };
    services.displayManager.autoLogin.enable = lib.mkForce false;
    services.journald.settings.Journal.Storage = "persistent";
    environment.global-persistence.directories = [
      {
        directory = "/var/log/journal";
        group = "systemd-journal";
        mode = "2755";
      }
    ];
    services.displayManager.defaultSession =
      {
        plasma = "plasma";
        gnome = "gnome";
        umbriel = "umbriel";
      }
      .${config.desktop.defaultSession};

    assertions = [
      {
        assertion = config.desktop.loginManager != "sddm" || config.services.displayManager.sddm.enable;
        message = "The SDDM login manager requires services.displayManager.sddm.enable.";
      }
      {
        assertion = config.desktop.defaultSession != "gnome" || config.desktop.gnome.enable;
        message = "The default GNOME session requires desktop.gnome.enable.";
      }
      {
        assertion = config.desktop.defaultSession != "umbriel" || config.desktop.umbriel.enable;
        message = "The default Umbriel session requires desktop.umbriel.enable.";
      }
      {
        assertion =
          config.desktop.defaultSession != "plasma" || config.services.desktopManager.plasma6.enable;
        message = "The default Plasma session requires services.desktopManager.plasma6.enable.";
      }
    ];
  };
}
