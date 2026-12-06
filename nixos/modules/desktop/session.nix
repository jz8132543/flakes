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
        "greetd"
      ];
      default = "sddm";
      description = "Display manager that owns the desktop login seat.";
    };
    defaultSession = lib.mkOption {
      type = lib.types.enum [
        "plasma"
        "hyprland"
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
    services.desktopManager.plasma6.enable = builtins.elem config.desktop.defaultSession [
      "plasma"
      "hyprland"
    ];
    programs.hyprland.enable = config.desktop.defaultSession == "hyprland";
    programs.hyprland.withUWSM = config.desktop.defaultSession == "hyprland";
    services.displayManager.sddm.enable = config.desktop.loginManager == "sddm";
    services.displayManager.sddm.wayland.enable = true;
    services.displayManager.sddm.settings.General.DisplayServer = "wayland";
    services.greetd.enable = config.desktop.loginManager == "greetd";
    services.greetd.settings.default_session = lib.mkIf (config.desktop.loginManager == "greetd") {
      command = "${pkgs.tuigreet}/bin/tuigreet --time --remember --remember-session --sessions ${config.services.displayManager.sessionData.desktops}/share/wayland-sessions --default-session '^hyprland-uwsm$'";
      user = "greeter";
    };
    xdg.portal = {
      enable = true;
      extraPortals =
        lib.optionals config.services.desktopManager.plasma6.enable [
          pkgs.kdePackages.xdg-desktop-portal-kde
        ]
        ++ lib.optionals (config.desktop.defaultSession == "hyprland") [
          pkgs.xdg-desktop-portal-hyprland
          pkgs.xdg-desktop-portal-gtk
        ];
      config = lib.mkMerge [
        (lib.mkIf config.services.desktopManager.plasma6.enable {
          plasma = {
            default = [ "kde" ];
            "org.freedesktop.impl.portal.FileChooser" = [ "kde" ];
          };
        })
        (lib.mkIf (config.desktop.defaultSession == "hyprland") {
          Hyprland.default = [
            "hyprland"
            "gtk"
          ];
        })
      ];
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
        hyprland = "hyprland-uwsm";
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
      {
        assertion = config.desktop.loginManager != "greetd" || config.desktop.defaultSession == "hyprland";
        message = "The greetd desktop profile currently requires Hyprland as its default session.";
      }
    ];
  };
}
