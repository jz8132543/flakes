{
  config,
  lib,
  options,
  pkgs,
  ...
}:
let
  # Module availability avoids a systemd.services/backups evaluation cycle.
  hasKoofrMount = options.services.koofr ? mount;
  rcloneArgs = lib.escapeShellArgs (
    [
      "serve"
      "restic"
      "--stdio"
      "--b2-hard-delete"
    ]
    ++ lib.cli.toCommandLineGNU { } config.services.koofr.rcloneOptions
  );
in
{
  imports = [ ./credentials.nix ];

  sops.secrets."restic/RESTIC_PASSWORD" = { };
  services.restic.backups.koofr = {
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
    # Selecting this transport alone does not choose which private data to upload.
    timerConfig = lib.mkDefault null;
    runCheck = lib.mkDefault true;
    checkOpts = [ "--with-cache" ];
    # No automatic forget/prune until a retention policy is explicitly selected.
  }
  // lib.optionalAttrs (!hasKoofrMount) {
    rcloneConfigFile = config.services.koofr.configFile;
    # Restic's backend connection cap, separate from rclone's --transfers.
    # Keep transport tuning in rclone's child argv rather than its environment.
    extraOptions = [
      "rclone.connections=4"
      "rclone.args=${rcloneArgs}"
    ];
  };
  systemd.services.restic-backups-koofr = lib.mkIf (config.services.restic.backups ? koofr) {
    requires = [
      "koofr-config.service"
    ]
    ++ lib.optional hasKoofrMount "koofr-mount.service";
    after = [
      "koofr-config.service"
    ]
    ++ lib.optional hasKoofrMount "koofr-mount.service";
    path = lib.optional (!hasKoofrMount) pkgs.rclone;
    serviceConfig = {
      Nice = 10;
      IOSchedulingClass = "best-effort";
      IOSchedulingPriority = 7;
    };
  };
}
