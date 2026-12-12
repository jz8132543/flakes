{
  config,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  arx8 = osConfig.networking.hostName == "arx8";
  textGraph = type: sensor: title: {
    inherit type title;
    _v = 4;
    sensorsType = [ sensor ];
    sizes = [
      (-1)
      (-1)
    ];
    fontSize = -1;
    titleWhen = "always";
    colors = [
      "textColor"
      "highlightColor"
    ];
  };
  colorizer = "luisbocanegra.panel.colorizer";
  sleek = "${pkgs.plasma-panel-colorizer}/share/plasma/plasmoids/${colorizer}/contents/ui/presets/Sleek";
  whiteSleek = pkgs.runCommand "panel-colorizer-sleek-white" { nativeBuildInputs = [ pkgs.jq ]; } ''
    mkdir -p "$out/Sleek"
    jq -e '.globalSettings.panel.normal.backgroundColor += {sourceType: 0, custom: "#ffffff", alpha: 1}' \
      ${sleek}/settings.json > "$out/Sleek/settings.json"
    ln -s ${sleek}/preview.png "$out/Sleek/preview.png"
  '';
  whiteDock = pkgs.runCommand "panel-colorizer-dock-white" { nativeBuildInputs = [ pkgs.jq ]; } ''
    mkdir -p "$out/Dock"
    jq -e '.globalSettings.panel.normal.backgroundColor += {sourceType: 0, custom: "#ffffff", alpha: 0.85}' \
      ${sleek}/settings.json > "$out/Dock/settings.json"
    ln -s ${sleek}/preview.png "$out/Dock/preview.png"
  '';
in
lib.mkIf config.programs.plasma.enable {
  home.packages = with pkgs; [
    plasma-netspeed-widget
    plasma-resources-monitor
    plasma-thermal-monitor
  ];
  xdg.configFile."panel-colorizer/presets/Sleek".source = "${whiteSleek}/Sleek";
  xdg.configFile."panel-colorizer/presets/Dock".source = "${whiteDock}/Dock";
  programs.plasma = {
    # Plasma 6 registers both sequences on this action, not on a particular Dock applet.
    shortcuts.plasmashell."activate application launcher" = [
      "Meta"
      "Alt+F1"
    ];
    configFile.kwinrc.ModifierOnlyShortcuts.Meta = null;

    panels = [
      {
        location = "top";
        height = 32;
        lengthMode = "fill";
        widgets = [
          "org.kde.plasma.kickoff"
          {
            name = "org.kde.plasma.appmenu";
            config.Appearance.compactView = false;
          }
          { panelSpacer.expanding = true; }
          {
            applicationTitleBar = {
              behavior = {
                activeTaskSource = "activeTask";
                filterByScreen = false;
              };
              layout = {
                elements = [ "windowTitle" ];
                horizontalAlignment = "center";
                verticalAlignment = "center";
                fillFreeSpace = false;
                showDisabledElements = "hide";
              };
              windowTitle = {
                source = "decoration";
                hideEmptyTitle = true;
                horizontalAlignment = "center";
                font = {
                  bold = false;
                  fit = "fixedSize";
                  size = config.programs.plasma.fonts.general.pointSize;
                };
              };
            };
          }
          { panelSpacer.expanding = true; }
          {
            name = pkgs.plasma-resources-monitor.plasmoidId;
            config = {
              General.graphs = builtins.toJSON [
                (textGraph "cpuText" "usage" "CPU")
                (textGraph "memoryText" "physical-percent" "RAM")
              ];
              General.clickApplication = "file://${pkgs.kdePackages.plasma-systemmonitor}/share/applications/org.kde.plasma-systemmonitor.desktop";
              Appearance.graphSpacing = 4;
            };
          }
          {
            name = pkgs.plasma-thermal-monitor.plasmoidId;
            config.General.sensors = builtins.toJSON [
              {
                name = if arx8 then "Tctl" else "CPU";
                sensorId = "cpu/all/maximumTemperature";
              }
            ];
            config.Appearance.showUnit = true;
          }
          "org.kde.plasma.systemtray"
          "org.kde.plasma.digitalclock"
          {
            name = colorizer;
            config.General = {
              isEnabled = true;
              hideWidget = true;
              enableDBusService = false;
              presetAutoloading = builtins.toJSON {
                enabled = true;
                normal = "${whiteSleek}/Sleek";
              };
            };
          }
        ];
      }
      {
        location = "bottom";
        alignment = "center";
        height = 52;
        hiding = "autohide";
        lengthMode = "fit";
        floating = true;
        widgets = [
          "org.kde.plasma.icontasks"
          {
            name = pkgs.plasma-netspeed-widget.plasmoidId;
            config.General = {
              showSeparately = true;
              showLowSpeeds = true;
              showUnits = true;
              shortUnits = true;
              speedUnits = "bytes";
            };
          }
          "org.kde.plasma.showdesktop"
          {
            name = colorizer;
            config.General = {
              isEnabled = true;
              hideWidget = true;
              enableDBusService = false;
              presetAutoloading = builtins.toJSON {
                enabled = true;
                normal = "${whiteDock}/Dock";
              };
            };
          }
        ];
      }
    ];
  };
}
