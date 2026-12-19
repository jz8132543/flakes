{ lib, ... }:
{
  services.displayManager = {
    autoLogin.enable = lib.mkForce false;
    sddm = {
      enable = true;
      autoNumlock = true;
    };
  };

  services.journald.settings.Journal.Storage = "persistent";
  environment.global-persistence.directories = [
    {
      directory = "/var/log/journal";
      group = "systemd-journal";
      mode = "2755";
    }
  ];
}
