{
  config,
  pkgs,
  lib,
  ...
}:
let
  framework = config.i18n.inputMethod.type;
  rimeUserData = pkgs.rime-deploy.override {
    inherit framework;
    inherit (config.desktop.inputMethod) terminalEnglishApps;
  };
in
{
  options.desktop.inputMethod = {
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

    environment.variables.SDL_IM_MODULE = lib.mkIf (framework == "fcitx5") "fcitx";

    # Build the fully deployed Rime data as part of the system closure so the
    # first Rime launch does not need to run rime_deployer at runtime.
    system.build.rimeUserData = rimeUserData;
    system.extraDependencies = lib.mkAfter [ rimeUserData ];

    i18n.inputMethod = {
      enable = true;
      type = lib.mkDefault "ibus";
      fcitx5 = lib.mkIf (framework == "fcitx5") {
        waylandFrontend = true;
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
      ibus = lib.mkIf (framework == "ibus") {
        engines = with pkgs.ibus-engines; [ rime ];
        waylandFrontend = false;
      };
    };
  };
}
