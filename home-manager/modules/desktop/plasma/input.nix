{
  lib,
  osConfig,
  ...
}:
{
  programs.plasma = {
    input.keyboard.numlockOnStartup = "on";
    input.touchpads = lib.optional (osConfig.networking.hostName == "arx8") {
      name = "SYNA2BA6:00 06CB:CEFE Touchpad";
      vendorId = "06cb";
      productId = "cefe";
      naturalScroll = true;
      scrollMethod = "twoFingers";
    };
    configFile.kwinrc.Wayland.InputMethod = lib.mkIf (
      osConfig.i18n.inputMethod.type == "fcitx5"
    ) "${osConfig.i18n.inputMethod.package}/share/applications/org.fcitx.Fcitx5.desktop";
  };
}
