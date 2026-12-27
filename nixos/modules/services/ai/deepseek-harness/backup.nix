{
  config,
  lib,
  options,
  pkgs,
  ...
}:
let
  cfg = config.services.ai.deepseek-harness;
  database = "/var/lib/dsh/home/sessions/.segments/sessions.sqlite";
  snapshot = "/run/restic-backups-dsh/dsh/sessions.sqlite";
  repository = "/mnt/koofr/Services/restic/${config.networking.hostName}/deepseek-harness";
  passwordFile = config.sops.secrets."restic/RESTIC_PASSWORD".path;
  tools = import ../../../../../pkgs/deepseek-harness/backup.nix {
    inherit
      pkgs
      repository
      passwordFile
      ;
  };
in
{
  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion =
          options.services ? koofr
          && options.services.koofr ? mount
          && config.services.koofr.mount.mountPoint == "/mnt/koofr";
        message = "DSH Restic backup requires the existing Koofr mount at /mnt/koofr.";
      }
    ];

    sops.secrets."restic/RESTIC_PASSWORD".sopsFile = config.sops-file.get "common.yaml";

    services.restic.backups.dsh = {
      inherit repository passwordFile;
      paths = [ "/var/lib/dsh" ];
      exclude = [
        database
        "${database}-shm"
        "${database}-wal"
      ];
      dynamicFilesFrom = "printf '%s\\n' ${lib.escapeShellArg snapshot}";
      backupPrepareCommand = lib.escapeShellArgs [
        (lib.getExe tools.snapshot)
        database
        snapshot
      ];
      backupCleanupCommand = "${pkgs.coreutils}/bin/rm -f -- ${lib.escapeShellArg snapshot}";
      initialize = true;
      runCheck = true;
      pruneOpts = [
        "--keep-daily 7"
        "--keep-weekly 4"
        "--keep-monthly 3"
      ];
    };

    environment.systemPackages = [ tools.restore ];

    systemd.services.restic-backups-dsh = {
      requires = [
        "deepseek-harness.service"
        "koofr-mount.service"
        "sops-install-secrets.service"
      ];
      after = [
        "deepseek-harness.service"
        "koofr-mount.service"
        "sops-install-secrets.service"
      ];
    };
  };
}
