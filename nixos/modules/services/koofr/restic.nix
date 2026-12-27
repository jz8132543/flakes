{
  config,
  lib,
  options,
  pkgs,
  ...
}:
let
  hasKoofrMount = options.services.koofr ? mount;
in
{
  imports = [ ./credentials.nix ];

  sops.secrets."restic/RESTIC_PASSWORD" = { };
  services.rustic.backups.koofr = {
    repository = lib.mkDefault (
      if hasKoofrMount then
        "/mnt/koofr/Services/restic/${config.networking.hostName}"
      else
        "rclone:koofr:Services/restic/${config.networking.hostName}"
    );
    passwordFile = lib.mkDefault config.sops.secrets."restic/RESTIC_PASSWORD".path;
    exclude = [
      "/mnt/koofr"
      "/var/lib/koofr-vfs"
    ];
    initialize = lib.mkDefault true;
    timerConfig = lib.mkDefault null;
    runCheck = lib.mkDefault true;
  }
  // lib.optionalAttrs (!hasKoofrMount) {
    rcloneConfigFile = config.services.koofr.configFile;
    rcloneOptions = config.services.koofr.rcloneOptions;
  };

  systemd.services.rustic-backups-koofr = lib.mkIf (config.services.rustic.backups ? koofr) {
    requires = [ "koofr-config.service" ] ++ lib.optional hasKoofrMount "koofr-mount.service";
    after = [ "koofr-config.service" ] ++ lib.optional hasKoofrMount "koofr-mount.service";
    path = [ pkgs.rclone ];
    serviceConfig = {
      Nice = 10;
      IOSchedulingClass = "best-effort";
      IOSchedulingPriority = 7;
    };
  };
}
