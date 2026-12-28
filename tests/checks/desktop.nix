{
  config,
  lib,
  fra0Pkgs,
  ...
}:
{
  desktop-evaluation-test =
    let
      results = lib.genAttrs [ "arx8" "surface" ] (
        name:
        let
          cfg = config.flake.nixosConfigurations.${name}.config;
          btrfsBalanceTimer = if name == "arx8" then cfg.systemd.timers.btrfsBalance.timerConfig else { };
          home = cfg.home-manager.users.tippy;
          managedCodeSettings = lib.filter (path: lib.hasInfix "Code/User/settings.json" path) (
            builtins.attrNames home.home.file
          );
          plasma = home.programs.plasma;
          touchpad = lib.findFirst (
            device: device.name == "SYNA2BA6:00 06CB:CEFE Touchpad"
          ) null plasma.input.touchpads;
          inherit (cfg.services.displayManager) sddm;
          inherit (plasma.workspace) wallpaper;
          panelScript = plasma.startup.desktopScript.panels;
          resourcesMonitorWidgets = lib.concatLists (
            map (
              panel:
              lib.filter (
                widget: builtins.isAttrs widget && (widget.name or null) == "org.kde.plasma.resources-monitor"
              ) panel.widgets
            ) plasma.panels
          );
          networkSpeedGraphs = lib.filter (graph: graph.type == "networkText") (
            builtins.fromJSON (builtins.head resourcesMonitorWidgets).config.General.graphs
          );
          unsupportedNetworkWidgets = lib.concatLists (
            map (
              panel:
              lib.filter (
                widget: builtins.isAttrs widget && (widget.name or null) == "org.kde.netspeedWidget"
              ) panel.widgets
            ) plasma.panels
          );
          hasUnsupportedNetworkPackage = lib.any (
            package: lib.getName package == "plasma-netspeed-widget"
          ) home.home.packages;
          colorizerWidgets = lib.concatLists (
            map (
              panel:
              lib.filter (
                widget: builtins.isAttrs widget && (widget.name or null) == "luisbocanegra.panel.colorizer"
              ) panel.widgets
            ) plasma.panels
          );
          shellUnit = cfg.systemd.user.units."plasma-plasmashell.service".text or "";
          sddmInputConfig = cfg.environment.etc."sddm/kcminputrc".text;
        in
        assert cfg.services.desktopManager.plasma6.enable && plasma.enable;
        assert cfg.services.displayManager.defaultSession == "plasma";
        assert cfg.xdg.portal.config.common."org.freedesktop.impl.portal.Lockdown" == "none";
        assert sddm.enable && sddm.wayland.enable && sddm.wayland.compositor == "kwin";
        assert sddm.autoNumlock && sddm.settings.General.Numlock == "on";
        assert plasma.input.keyboard.numlockOnStartup == "on";
        assert sddmInputConfig == "[Keyboard]\nNumLock=0\n";
        assert lib.any (
          rule: lib.hasSuffix "/.config/kcminputrc - - - - /etc/sddm/kcminputrc" rule
        ) cfg.systemd.tmpfiles.rules;
        assert managedCodeSettings == [ ];
        assert home.programs.chromium.enable;
        assert lib.any (package: lib.getName package == "chromium") home.home.packages;
        assert !(lib.any (package: lib.getName package == "google-chrome") home.home.packages);
        assert
          home.xdg.mimeApps.defaultApplications."x-scheme-handler/http" == [
            "chromium-browser.desktop"
            "chromium.desktop"
          ];
        assert
          home.xdg.mimeApps.defaultApplications."x-scheme-handler/https" == [
            "chromium-browser.desktop"
            "chromium.desktop"
          ];
        assert home.home.sessionVariables.CHROME_BIN == lib.getExe home.programs.chromium.package;
        assert home.home.sessionVariables.CHROME_PATH == lib.getExe home.programs.chromium.package;
        assert lib.hasSuffix "/ScarletTree/contents/images/5120x2880.png" wallpaper;
        assert plasma.kscreenlocker.appearance.wallpaper == wallpaper;
        assert map (p: p.location) plasma.panels == [ "top" ] ++ lib.optional (name == "surface") "bottom";
        assert name != "arx8" || touchpad.scrollMethod == 1;
        assert name != "arx8" || cfg.systemd.services ? btrfsBalance;
        assert name != "arx8" || btrfsBalanceTimer.OnCalendar == "daily";
        assert name != "arx8" || btrfsBalanceTimer.AccuracySec == "1d";
        assert name != "arx8" || btrfsBalanceTimer.Persistent;
        assert name != "arx8" || cfg.services.btrfs.autoScrub.enable;
        assert plasma.configFile.krunnerrc.Plugins.baloosearchEnabled.value == false;
        assert builtins.length networkSpeedGraphs == 1;
        assert
          (builtins.head networkSpeedGraphs).sensorsType == [
            false
            "kibibyte"
          ];
        assert (builtins.head networkSpeedGraphs).icons;
        assert unsupportedNetworkWidgets == [ ];
        assert !hasUnsupportedNetworkPackage;
        assert colorizerWidgets == [ ];
        assert cfg.environment.sessionVariables.__GL_SYNC_TO_VBLANK == "1";
        assert lib.hasInfix "Environment=QSG_RHI_BACKEND=vulkan" shellUnit == (name == "arx8");
        assert lib.hasInfix "UnsetEnvironment=__GL_SYNC_TO_VBLANK" shellUnit == (name == "arx8");
        assert lib.hasInfix "org.kde.plasma.kickoff" panelScript.text;
        assert lib.hasInfix ''writeConfig("extraItems",'' panelScript.text;
        assert !lib.hasInfix "desktop-appletsrc" panelScript.preCommands;
        assert !(cfg.environment.sessionVariables ? QSG_RHI_BACKEND);
        {
          system = builtins.unsafeDiscardStringContext cfg.system.build.toplevel.drvPath;
          home = builtins.unsafeDiscardStringContext home.home.activationPackage.drvPath;
          inherit (sddm) theme;
          inherit wallpaper;
        }
      );
    in
    fra0Pkgs.runCommand "desktop-evaluation-test" { result = builtins.toJSON results; } ''
      ${lib.concatMapStringsSep "\n" (host: ''
        test -s ${host.theme}/Main.qml
        test -s ${host.wallpaper}
        grep -Fx 'background=${host.wallpaper}' ${host.theme}/theme.conf.user
      '') (builtins.attrValues results)}
      printf '%s\n' "$result" > "$out"
    '';

  noctalia-sysmon-cards-test = fra0Pkgs.runCommand "noctalia-sysmon-cards-test" { } ''
    ${fra0Pkgs.luajit}/bin/luajit ${../noctalia-sysmon-cards-test.lua} \
      ${../../home-manager/modules/desktop/noctalia/sysmon-cards/card.luau}
    touch "$out"
  '';

  wallpaper-hdr-test =
    let
      pkgs = config.flake.nixosConfigurations.arx8.pkgs;
    in
    pkgs.runCommand "wallpaper-hdr-test"
      {
        nativeBuildInputs = [
          (pkgs.python3.withPackages (p: [
            p.numpy
            p.pillow
          ]))
        ];
      }
      ''
        python3 -B ${../wallpaper-hdr-test.py} ${../../pkgs/wallpaper/hdr.py} \
          ${pkgs.wallpaper.hdr}/wallpaper-hdr.png \
          ${pkgs.wallpaper.showcase}/wallpaper.png \
          ${pkgs.wallpaper.showcaseHdr}/wallpaper-hdr.png \
          ${pkgs.wallpaper.showcaseLockscreen}/lockscreen.png
        touch "$out"
      '';

  mactahoe-migration-test =
    fra0Pkgs.runCommand "mactahoe-migration-test"
      {
        nativeBuildInputs = [ fra0Pkgs.python3 ];
        MIGRATION_SOURCE = ../../home-manager/modules/desktop/mactahoe/scripts/migration.py;
      }
      ''
        python3 -B ${../mactahoe-migration-test.py} -v
        touch "$out"
      '';

  mactahoe-appearance-test =
    let
      pkgs = config.flake.nixosConfigurations.arx8.pkgs;
    in
    pkgs.runCommand "mactahoe-appearance-test"
      {
        nativeBuildInputs = [ pkgs.python3 ];
        APPEARANCE_SOURCE = ../../home-manager/modules/desktop/mactahoe/scripts/appearance.py;
      }
      ''
        python3 -B ${../mactahoe-appearance-test.py} -v
        touch "$out"
      '';

  mactahoe-firefox-test =
    fra0Pkgs.runCommand "mactahoe-firefox-test"
      {
        nativeBuildInputs = [ fra0Pkgs.python3 ];
        FIREFOX_SOURCE = ../../home-manager/modules/desktop/mactahoe/scripts/firefox.py;
        FIREFOX_MODULE_SOURCE = ../../home-manager/modules/desktop/mactahoe/firefox.nix;
      }
      ''
        python3 -B ${../mactahoe-firefox-test.py} -v
        touch "$out"
      '';

  mactahoe-startup-assets-test =
    let
      host = config.flake.nixosConfigurations.arx8;
    in
    host.pkgs.runCommand "mactahoe-startup-assets-test"
      {
        nativeBuildInputs = [ host.pkgs.python3 ];
        STARTUP_SOURCE = ../../nixos/modules/desktop/mactahoe/assets;
        STARTUP_PACKAGE = host.config.desktop.mactahoe.startupPackage;
        PLYMOUTH_PLUGIN = "${host.config.boot.plymouth.package}/lib/plymouth/script.so";
      }
      ''
        python3 -B ${../mactahoe-startup-assets-test.py} -v
        touch "$out"
      '';
}
// lib.genAttrs [ "rime-state-test" "fcitx5-rime-state-test" ] (
  testName:
  let
    isFcitx = testName == "fcitx5-rime-state-test";
    cfg =
      (config.flake.nixosConfigurations.arx8.extendModules {
        modules = [
          { i18n.inputMethod.type = lib.mkForce (if isFcitx then "fcitx5" else "ibus"); }
        ];
      }).config;
    home = cfg.home-manager.users.tippy;
  in
  fra0Pkgs.runCommand testName
    {
      nativeBuildInputs = [
        fra0Pkgs.python3
        fra0Pkgs.bash
        fra0Pkgs.stdenv.cc
      ];
      buildInputs = [ fra0Pkgs.librime ];
      RIME_DATA = cfg.system.build.rimeUserData;
      RIME_HOME = home.home.homeDirectory;
      RIME_INIT = home.home.activation.initializeRimeState.data;
      RIME_SUBDIR = if isFcitx then ".local/share/fcitx5/rime" else ".config/ibus/rime";
      FCITX_CONFIG = if isFcitx then home.xdg.configFile."fcitx5/config".source else "";
      FCITX_PROFILE = if isFcitx then home.xdg.configFile."fcitx5/profile".source else "";
      CHROMIUM_ARGS = if isFcitx then builtins.toJSON home.programs.chromium.commandLineArgs else "[]";
    }
    ''
      cc ${../rime-smoke-test.c} -lrime -o rime-smoke-test
      export RIME_SMOKE="$PWD/rime-smoke-test"
      python3 -B ${../rime-state-test.py} -v
      touch "$out"
    ''
)
