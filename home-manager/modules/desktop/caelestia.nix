{
  inputs,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  enabled =
    lib.attrByPath [ "desktop" "caelestia" "enable" ] false osConfig
    && lib.attrByPath [ "desktop" "defaultSession" ] null osConfig == "hyprland";
  plasmaSelected = lib.attrByPath [ "desktop" "defaultSession" ] null osConfig == "plasma";
  dots = inputs.caelestia-dots;
  hyprDots = pkgs.runCommand "caelestia-hypr-dots" { nativeBuildInputs = [ pkgs.python3 ]; } ''
    cp -r ${dots}/hypr "$out"
    chmod -R u+w "$out"
    python3 - "$out/hyprland/execs.lua" <<'PY'
    from pathlib import Path
    import sys

    path = Path(sys.argv[1])
    content = path.read_text()
    content = content.replace(
        '/usr/lib/polkit-gnome/polkit-gnome-authentication-agent-1',
        '${pkgs.polkit_gnome}/libexec/polkit-gnome-authentication-agent-1',
    )
    content = content.replace(
        '/usr/lib/geoclue-2.0/demos/agent',
        '${pkgs.geoclue2}/libexec/geoclue-2.0/demos/agent',
    )
    path.write_text(content)
    PY
  '';
  shellModule = inputs.caelestia-shell.homeManagerModules.default;
in
{
  imports = [
    shellModule
    inputs.plasma-manager.homeModules.plasma-manager
  ];

  config = lib.mkMerge [
    (lib.mkIf enabled {
      programs.caelestia = {
        enable = true;
        systemd = {
          enable = false;
        };
        cli.enable = true;
      };

      home.packages = [
        pkgs.zed-editor
        pkgs.alejandra
        pkgs.nixd
        pkgs.kdePackages.qtdeclarative
      ];

      xdg.configFile = {
        "hypr" = {
          source = hyprDots;
          recursive = true;
        };
        "caelestia/hypr-vars.lua".text = ''
          return {
            terminal = "${pkgs.foot}/bin/foot",
            browser = "${pkgs.firefox}/bin/firefox",
            editor = "${pkgs.vscode}/bin/code",
            fileExplorer = "${pkgs.xfce.thunar}/bin/thunar",
            audioSettings = "${pkgs.pwvucontrol}/bin/pwvucontrol",
            cursorTheme = "MacTahoe-cursors",
          }
        '';
        "zed/settings.json".source = "${dots}/zed/settings.json";
        "zed/keymap.json".source = "${dots}/zed/keymap.json";
      };

      home.global-persistence.directories = [
        {
          directory = ".local/share/caelestia";
          mode = "0700";
        }
        {
          directory = ".local/state/caelestia";
          mode = "0700";
        }
      ];

      xdg.dataFile."applications/org.fcitx.Fcitx5.desktop" = {
        source = "${osConfig.i18n.inputMethod.package}/share/applications/org.fcitx.Fcitx5.desktop";
        force = true;
      };
      home.sessionVariables = {
        XMODIFIERS = "@im=fcitx";
        QT_IM_MODULE = "fcitx";
        SDL_IM_MODULE = "fcitx";
        GLFW_IM_MODULE = "ibus";
      };

      systemd.user.services.fcitx5 = {
        Unit = {
          Description = "Fcitx 5 input method for Hyprland";
          PartOf = [ "graphical-session.target" ];
          After = [ "graphical-session.target" ];
        };
        Service = {
          ExecStart = "${pkgs.fcitx5}/bin/fcitx5 --replace";
          Restart = "on-failure";
        };
        Install.WantedBy = [ "graphical-session.target" ];
      };

    })
    (lib.mkIf plasmaSelected {
      programs.plasma.enable = true;
      programs.plasma.workspace.wallpaper = "${pkgs.wallpaper}/wallpaper.jpg";
    })
  ];
}
