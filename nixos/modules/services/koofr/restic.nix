{
  config,
  lib,
  pkgs,
  ...
}:
{
  imports = [ ./credentials.nix ];

  sops.secrets."restic/RESTIC_PASSWORD" = { };
  services.restic.backups.koofr = {
    repository = lib.mkDefault "rclone:koofr:Backups/restic/${config.networking.hostName}";
    passwordFile = lib.mkDefault config.sops.secrets."restic/RESTIC_PASSWORD".path;
    rcloneConfigFile = config.services.koofr.configFile;
    rcloneOptions = config.services.koofr.rcloneOptions;
    extraOptions = [ "rclone.connections=4" ];
    exclude = [
      "/mnt/koofr"
      "/var/lib/koofr-vfs"
    ];
    initialize = lib.mkDefault true;
    # Selecting this transport alone does not choose which private data to upload.
    timerConfig = lib.mkDefault null;
    runCheck = lib.mkDefault true;
    checkOpts = [ "--with-cache" ];
    # No automatic forget/prune until a retention policy is explicitly selected.
  };
  systemd.services.restic-backups-koofr = lib.mkIf (config.services.restic.backups ? koofr) {
    requires = [ "koofr-config.service" ];
    after = [ "koofr-config.service" ];
    path = [ pkgs.rclone ];
    serviceConfig = {
      Nice = 10;
      IOSchedulingClass = "best-effort";
      IOSchedulingPriority = 7;
    };
  };
}
