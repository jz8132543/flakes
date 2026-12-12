{
  config,
  lib,
  osConfig,
  ...
}:
lib.mkIf config.programs.plasma.enable {
  programs.plasma = {
    input.touchpads = lib.optional (osConfig.networking.hostName == "arx8") {
      name = "SYNA2BA6:00 06CB:CEFE Touchpad";
      vendorId = "06cb";
      productId = "cefe";
      naturalScroll = true;
    };
    configFile.kwinrc.Wayland.InputMethod = lib.mkIf (
      osConfig.i18n.inputMethod.type == "fcitx5"
    ) "${osConfig.i18n.inputMethod.package}/share/applications/org.fcitx.Fcitx5.desktop";
  };
}
