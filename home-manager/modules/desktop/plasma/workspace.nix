{
  inputs,
  lib,
  osConfig,
  pkgs,
  ...
}:
{
  imports = [ inputs.plasma-manager.homeModules.plasma-manager ];

  config = lib.mkIf (osConfig.services.desktopManager.plasma6.enable or false) {
    programs.plasma = {
      enable = true;
      workspace = {
        colorScheme = "BreezeLight";
        theme = "default";
        wallpaper = osConfig.desktop.plasma.wallpaper;
        wallpaperFillMode = "preserveAspectCrop";
      };
      fonts.general = {
        family = builtins.head osConfig.fonts.fontconfig.defaultFonts.sansSerif;
        pointSize = 10;
      };
      desktop = {
        widgets = [ ];
        icons.arrangement = "topToBottom";
      };
      configFile.kcminputrc.Keyboard.NumLock = 0;
      configFile.baloofilerc."Basic Settings"."Indexing-Enabled" = false;
      configFile."plasma-org.kde.plasma.desktop-appletsrc"."Containments/326/Applets/334/General".extraItems =
        lib.concatStringsSep "," [
          "org.kde.plasma.cameraindicator"
          "org.kde.plasma.clipboard"
          "org.kde.plasma.devicenotifier"
          "org.kde.plasma.manage-inputmethod"
          "org.kde.plasma.mediacontroller"
          "org.kde.plasma.notifications"
          "org.kde.plasma.dwellclicker"
          "org.kde.plasma.keyboardlayout"
          "org.kde.kscreen"
          "org.kde.plasma.battery"
          "org.kde.plasma.bluetooth"
          "org.kde.plasma.brightness"
          "org.kde.plasma.networkmanagement"
          "org.kde.plasma.printmanager"
          "org.kde.plasma.volume"
          "org.kde.plasma.keyboardindicator"
        ];
      kwin.virtualDesktops.rows = 1;
      configFile.kwinrc = {
        Plugins.dynamic_workspacesEnabled = true;
        Plugins.blurEnabled = false;
        Plugins.better_blur_dxEnabled = true;
        Script-dynamic_workspaces.keepEmptyMiddleDesktops = false;
      };

      # Plasma 6.8 removed evaluateScript from the PlasmaShell D-Bus API.
      # Plasma Manager's desktop scripts still call it and block login for 25s.
      startup.desktopScript = lib.mkForce { };
    };

    home.packages = [ pkgs.kdePackages.dynamic-workspaces ];

    dconf.settings."org/gnome/desktop/interface" = {
      color-scheme = "prefer-light";
      gtk-theme = "Breeze";
    };

    xdg.configFile."autostart/org.kde.discover.notifier.desktop".text = ''
      [Desktop Entry]
      Type=Application
      Name=Discover Notifier
      Hidden=true
    '';
  };
}
