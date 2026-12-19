{
  config,
  inputs,
  osConfig,
  pkgs,
  ...
}:
{
  imports = [ inputs.plasma-manager.homeModules.plasma-manager ];

  programs.plasma = {
    enable = true;
    workspace = {
      colorScheme = "BreezeLight";
      theme = "default";
      wallpaper = "${pkgs.kdePackages.plasma-workspace-wallpapers}/share/wallpapers/ScarletTree/contents/images/5120x2880.png";
      wallpaperFillMode = "preserveAspectCrop";
    };
    kscreenlocker.appearance.wallpaper = config.programs.plasma.workspace.wallpaper;
    fonts.general = {
      family = builtins.head osConfig.fonts.fontconfig.defaultFonts.sansSerif;
      pointSize = 10;
    };
    desktop = {
      widgets = [ ];
      icons.arrangement = "topToBottom";
    };
    kwin = {
      virtualDesktops.rows = 1;
      effects.blur.enable = false;
    };
    configFile = {
      baloofilerc."Basic Settings"."Indexing-Enabled" = false;
      krunnerrc.Plugins.baloosearchEnabled = false;
      kwinrc = {
        Plugins.dynamic_workspacesEnabled = true;
        Plugins.better_blur_dxEnabled = true;
        Script-dynamic_workspaces.keepEmptyMiddleDesktops = false;
      };
    };
  };

  home.packages = [ pkgs.kdePackages.dynamic-workspaces ];
  # Keep the hashes of applied layouts across boots so unchanged panels keep their IDs.
  home.global-persistence.directories = [ ".local/share/plasma-manager" ];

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
}
