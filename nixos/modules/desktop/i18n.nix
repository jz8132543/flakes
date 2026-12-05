{
  config,
  pkgs,
  lib,
  ...
}:
let
  cfg = config.desktop.inputMethod;
  rimeUserData = pkgs.rime-deploy.override {
    inherit (cfg) framework;
    inherit (cfg) terminalEnglishApps;
  };
in
{
  options.desktop.inputMethod = {
    framework = lib.mkOption {
      type = lib.types.enum [
        "fcitx5"
        "ibus"
      ];
      default = "ibus";
      description = "The active desktop input method frontend.";
    };

    terminalEnglishApps = lib.mkOption {
      type = with lib.types; listOf str;
      default = [
        "kitty"
        "Alacritty"
        "alacritty"
        "foot"
        "neovide"
        "org.wezfurlong.wezterm"
        "org.gnome.Console"
        "gnome-terminal-server"
        "com.raggesilver.BlackBox"
        "konsole"
        "org.kde.konsole"
      ];
      description = "Rime app ids/classes that should default to ASCII mode.";
    };
  };

  config = {
    time.timeZone = "Asia/Shanghai";

    environment.systemPackages = lib.mkIf (
      cfg.framework == "fcitx5" && config.services.desktopManager.plasma6.enable
    ) [ config.i18n.inputMethod.package ];
    environment.etc."xdg/autostart/org.fcitx.Fcitx5.desktop" =
      lib.mkIf (cfg.framework == "fcitx5" && config.services.desktopManager.plasma6.enable)
        {
          text = ''
            [Desktop Entry]
            Type=Application
            Name=Fcitx 5
            Hidden=true
          '';
        };

    # 移除自定义 supportedLocales，使用 upstream 预构建的全量 glibcLocales，
    # 彻底避免每次 glibc 更新时在本地从源码重新编译 glibc-locales (可节省数分钟构建时间)
    # i18n.supportedLocales = [ "all" ];

    # Build the fully deployed Rime data as part of the system closure so the
    # first Rime launch does not need to run rime_deployer at runtime.
    system.build.rimeUserData = rimeUserData;
    system.extraDependencies = lib.mkAfter [ rimeUserData ];

    i18n.inputMethod = {
      enable = true;
      type = cfg.framework;
    }
    // lib.optionalAttrs (cfg.framework == "fcitx5") {
      fcitx5 = {
        addons = with pkgs; [
          fcitx5-gtk
          qt6Packages.fcitx5-qt
          fcitx5-rime
          qt6Packages.fcitx5-chinese-addons
          librime
          librime-lua
          librime-octagram
        ];
      };
    }
    // lib.optionalAttrs (cfg.framework == "ibus") {
      ibus = {
        engines = with pkgs.ibus-engines; [ rime ];
        waylandFrontend = false;
      };
    };
  };
}
