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
  trayItems = [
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
in
{
  home.packages = with pkgs; [
    plasma-resources-monitor
    plasma-thermal-monitor
  ];
  programs.plasma = {
    # The layout script already replaces the panels. Keep the appletsrc persistence symlink.
    startup.desktopScript.panels.preCommands = lib.mkForce "";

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
          { appMenu.settings.Appearance.compactView = false; }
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
                {
                  _v = 4;
                  type = "networkText";
                  sensorsType = [
                    false
                    "kibibyte"
                  ];
                  sizes = [
                    (-1)
                    (-1)
                  ];
                  fontSize = -1;
                  colors = [
                    "highlightColor"
                    "positiveTextColor"
                  ];
                  ignoredInterfaces = [ ];
                  icons = true;
                }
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
          { systemTray.items.extra = trayItems; }
          "org.kde.plasma.digitalclock"
        ];
      }
    ]
    # Auto-hiding the Dock can stall Plasma's NVIDIA EGL render thread on arx8.
    ++ lib.optional (!arx8) {
      location = "bottom";
      alignment = "center";
      height = 52;
      hiding = "autohide";
      lengthMode = "fit";
      widgets = [
        "org.kde.plasma.icontasks"
        "org.kde.plasma.showdesktop"
      ];
    };
  };
}
