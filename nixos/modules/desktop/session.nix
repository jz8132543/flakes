{
  config,
  lib,
  ...
}:
let
  sddmHome = config.users.users.sddm.home;
in
{
  services.displayManager = {
    autoLogin.enable = lib.mkForce false;
    sddm = {
      enable = true;
      autoNumlock = true;
      settings.General.Numlock = "on";
    };
  };

  environment.etc."sddm/kcminputrc".text = ''
    [Keyboard]
    NumLock=0
  '';

  # The KWin Wayland greeter reads NumLock from its own kcminputrc; SDDM's
  # General.Numlock setting alone does not initialize KWin's keyboard state.
  systemd.tmpfiles.rules = [
    "d ${sddmHome}/.config 0700 sddm sddm -"
    "L+ ${sddmHome}/.config/kcminputrc - - - - /etc/sddm/kcminputrc"
  ];

  services.journald.settings.Journal.Storage = "persistent";
  environment.global-persistence.directories = [
    {
      directory = "/var/log/journal";
      group = "systemd-journal";
      mode = "2755";
    }
  ];
}
