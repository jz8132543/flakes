{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Keep persisted SOPS key names so migration does not require secret re-encryption.
  pwFile = config.sops.secrets."restic/RESTIC_PASSWORD".path;
  repoFile = config.sops.secrets."restic/RESTIC_REPOSITORY".path;
  pgBackupLocation = config.services.postgresqlBackup.location or "/var/backup/postgresql";
  mysqlBackupLocation = config.services.mysqlBackup.location or "/var/backup/mysql";
  backupProfiles = config.services.rustic.backups;

  rusticRestore = pkgs.writeShellApplication {
    name = "rustic-restore";
    runtimeInputs = [
      pkgs.rustic
      pkgs.coreutils
    ];
    text = ''
      SNAPSHOT="''${1:-latest}"
      TARGET="''${2:-/}"
      SUBPATH="''${3:-}"

      export RUSTIC_PASSWORD_FILE="''${RUSTIC_PASSWORD_FILE:-${pwFile}}"
      REPOSITORY_FILE="''${RUSTIC_REPOSITORY_FILE:-${repoFile}}"
      if [ -z "''${RUSTIC_REPOSITORY:-}" ]; then
        if [ ! -r "$REPOSITORY_FILE" ]; then
          echo "Error: Rustic repository file is missing or unreadable." >&2
          exit 1
        fi
        RUSTIC_REPOSITORY="$(< "$REPOSITORY_FILE")"
        export RUSTIC_REPOSITORY
      fi

      if [ ! -r "$RUSTIC_PASSWORD_FILE" ]; then
        echo "Error: Rustic repository password file is missing or unreadable." >&2
        exit 1
      fi

      RESTORE_TARGET="$SNAPSHOT"
      if [ -n "$SUBPATH" ]; then
        RESTORE_TARGET="$SNAPSHOT:$SUBPATH"
      fi

      echo "==> Restoring Rustic snapshot [$RESTORE_TARGET] into [$TARGET]..."
      rustic restore "$RESTORE_TARGET" "$TARGET" --verify-existing
      echo "==> Restore completed. Rustic's --verify-existing checked matching destination files."
    '';
  };

  rusticRestorePostgres = pkgs.writeShellApplication {
    name = "rustic-restore-postgres";
    runtimeInputs = with pkgs; [
      (if config.services.postgresql.enable then config.services.postgresql.package else pkgs.postgresql)
      zstd
      gzip
      coreutils
      util-linux
      systemd
    ];
    text = ''
      BACKUP_DIR="${pgBackupLocation}"

      if [ ! -d "$BACKUP_DIR" ]; then
        echo "Error: PostgreSQL backup directory not found at $BACKUP_DIR" >&2
        exit 1
      fi

      echo "==> [PostgreSQL Restore] Ensuring PostgreSQL service is active..."
      systemctl start postgresql.service 2>/dev/null || true

      echo "==> [PostgreSQL Restore] Waiting for PostgreSQL service to be ready..."
      READY=0
      for _ in $(seq 1 30); do
        if pg_isready -h /run/postgresql -q; then
          READY=1
          break
        fi
        sleep 1
      done

      if [ "$READY" -eq 0 ]; then
        echo "Error: Timed out waiting for PostgreSQL to be ready." >&2
        exit 1
      fi

      if [ -f "$BACKUP_DIR/all.sql.zstd" ]; then
        echo "==> Found $BACKUP_DIR/all.sql.zstd. Restoring full cluster dump..."
        zstd -dc "$BACKUP_DIR/all.sql.zstd" | runuser -u postgres -- psql -v ON_ERROR_STOP=0
      elif [ -f "$BACKUP_DIR/all.sql.zst" ]; then
        echo "==> Found $BACKUP_DIR/all.sql.zst. Restoring full cluster dump..."
        zstd -dc "$BACKUP_DIR/all.sql.zst" | runuser -u postgres -- psql -v ON_ERROR_STOP=0
      elif [ -f "$BACKUP_DIR/all.sql.gz" ]; then
        echo "==> Found $BACKUP_DIR/all.sql.gz. Restoring full cluster dump..."
        gzip -dc "$BACKUP_DIR/all.sql.gz" | runuser -u postgres -- psql -v ON_ERROR_STOP=0
      elif [ -f "$BACKUP_DIR/all.sql" ]; then
        echo "==> Found $BACKUP_DIR/all.sql. Restoring full cluster dump..."
        runuser -u postgres -- psql -v ON_ERROR_STOP=0 < "$BACKUP_DIR/all.sql"
      else
        echo "==> Searching for individual database dumps in $BACKUP_DIR..."
        FOUND=0
        for dump in "$BACKUP_DIR"/*.sql.zstd "$BACKUP_DIR"/*.sql.zst "$BACKUP_DIR"/*.sql.gz "$BACKUP_DIR"/*.sql; do
          [ -f "$dump" ] || continue
          case "$dump" in
            *.sql.zstd)
              DBNAME="$(basename "$dump" .sql.zstd)"
              runuser -u postgres -- psql -c "CREATE DATABASE \"$DBNAME\";" 2>/dev/null || true
              zstd -dc "$dump" | runuser -u postgres -- psql -d "$DBNAME" -v ON_ERROR_STOP=0
              ;;
            *.sql.zst)
              DBNAME="$(basename "$dump" .sql.zst)"
              runuser -u postgres -- psql -c "CREATE DATABASE \"$DBNAME\";" 2>/dev/null || true
              zstd -dc "$dump" | runuser -u postgres -- psql -d "$DBNAME" -v ON_ERROR_STOP=0
              ;;
            *.sql.gz)
              DBNAME="$(basename "$dump" .sql.gz)"
              runuser -u postgres -- psql -c "CREATE DATABASE \"$DBNAME\";" 2>/dev/null || true
              gzip -dc "$dump" | runuser -u postgres -- psql -d "$DBNAME" -v ON_ERROR_STOP=0
              ;;
            *.sql)
              DBNAME="$(basename "$dump" .sql)"
              runuser -u postgres -- psql -c "CREATE DATABASE \"$DBNAME\";" 2>/dev/null || true
              runuser -u postgres -- psql -d "$DBNAME" -v ON_ERROR_STOP=0 < "$dump"
              ;;
          esac
          FOUND=1
        done
        if [ "$FOUND" -eq 0 ]; then
          echo "Warning: No dump files found in $BACKUP_DIR." >&2
        else
          echo "==> [PostgreSQL Restore] All individual database dumps restored successfully."
        fi
      fi
    '';
  };

  rusticRestoreAll = pkgs.writeShellApplication {
    name = "rustic-restore-all";
    runtimeInputs = [
      rusticRestore
      rusticRestorePostgres
      pkgs.coreutils
    ];
    text = ''
      SNAPSHOT="''${1:-latest}"
      echo "=========================================================="
      echo "  Starting Disaster Recovery via Rustic Snapshot: $SNAPSHOT"
      echo "=========================================================="

      echo ""
      echo "[Step 1/3] Restoring files and configurations..."
      rustic-restore "$SNAPSHOT" "/" || true

      echo ""
      echo "[Step 2/3] Restoring PostgreSQL databases from backup dumps..."
      if [ -d "${pgBackupLocation}" ]; then
        rustic-restore-postgres
      else
        echo "==> No PostgreSQL backup directory found, skipping."
      fi

      echo ""
      echo "[Step 3/3] Restoring MySQL databases from backup dumps..."
      if [ -d "${mysqlBackupLocation}" ] && command -v rustic-restore-mysql >/dev/null 2>&1; then
        rustic-restore-mysql
      else
        echo "==> MySQL backup directory not found or rustic-restore-mysql not installed, skipping."
      fi

      echo ""
      echo "=========================================================="
      echo "  Disaster Recovery completed."
      echo "=========================================================="
    '';
  };

  rrustic = pkgs.writeShellScriptBin "rrustic" ''
    set -euo pipefail
    if [ ! -r "${pwFile}" ] || [ ! -r "${repoFile}" ]; then
      echo "Error: SOPS Rustic credentials are missing or unreadable; run as root." >&2
      exit 1
    fi

    export RUSTIC_PASSWORD_FILE="${pwFile}"
    RUSTIC_REPOSITORY="$(< "${repoFile}")"
    export RUSTIC_REPOSITORY
    exec ${pkgs.rustic}/bin/rustic "$@"
  '';

  optionType =
    with lib.types;
    attrsOf (oneOf [
      str
      int
      bool
    ]);
  backupModule =
    { ... }:
    {
      options = {
        passwordFile = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
        };
        environmentFile = lib.mkOption {
          type = lib.types.nullOr lib.types.path;
          default = null;
        };
        repository = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
        };
        repositoryFile = lib.mkOption {
          type = lib.types.nullOr lib.types.path;
          default = null;
        };
        paths = lib.mkOption {
          type = lib.types.nullOr (lib.types.listOf lib.types.str);
          default = [ ];
        };
        dynamicFilesFrom = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
        };
        command = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
        };
        exclude = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
        };
        extraBackupArgs = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
        };
        forgetOptions = lib.mkOption {
          type = optionType;
          default = { };
        };
        initialize = lib.mkOption {
          type = lib.types.bool;
          default = false;
        };
        repositoryVersion = lib.mkOption {
          type = lib.types.enum [
            1
            2
          ];
          default = 2;
        };
        runCheck = lib.mkOption {
          type = lib.types.bool;
          default = false;
        };
        timerConfig = lib.mkOption {
          type = lib.types.nullOr optionType;
          default = {
            OnCalendar = "daily";
            Persistent = true;
          };
        };
        user = lib.mkOption {
          type = lib.types.str;
          default = "root";
        };
        noCache = lib.mkOption {
          type = lib.types.bool;
          default = false;
        };
        inhibitsSleep = lib.mkOption {
          type = lib.types.bool;
          default = false;
        };
        backupPrepareCommand = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
        };
        backupCleanupCommand = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
        };
        rcloneConfigFile = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
        };
        rcloneOptions = lib.mkOption {
          type = lib.types.nullOr optionType;
          default = null;
        };
        createWrapper = lib.mkOption {
          type = lib.types.bool;
          default = true;
        };
      };
    };

  backupWrapper =
    name: backup:
    pkgs.writeShellApplication {
      name = "rustic-${name}";
      runtimeInputs = [
        pkgs.rustic
        pkgs.rclone
        pkgs.coreutils
      ];
      text = ''
        ${lib.optionalString (
          backup.environmentFile != null
        ) "source ${lib.escapeShellArg (toString backup.environmentFile)}"}
        ${lib.optionalString (backup.passwordFile != null) ''
          export RUSTIC_PASSWORD_FILE=${lib.escapeShellArg backup.passwordFile}
        ''}
        ${lib.optionalString (backup.repository != null) ''
          export RUSTIC_REPOSITORY=${lib.escapeShellArg backup.repository}
        ''}
        ${lib.optionalString (backup.repositoryFile != null) ''
          RUSTIC_REPOSITORY="$(< ${lib.escapeShellArg (toString backup.repositoryFile)})"
          export RUSTIC_REPOSITORY
        ''}
        ${lib.optionalString (!backup.noCache) ''
          export RUSTIC_CACHE_DIR=${lib.escapeShellArg "/var/cache/rustic-backups-${name}"}
        ''}
        ${lib.optionalString (backup.rcloneConfigFile != null) ''
          export RCLONE_CONFIG=${lib.escapeShellArg backup.rcloneConfigFile}
        ''}
        ${lib.concatStringsSep "\n" (
          lib.mapAttrsToList (
            option: value:
            "export RCLONE_${lib.toUpper (builtins.replaceStrings [ "-" ] [ "_" ] option)}=${
              lib.escapeShellArg (if lib.isBool value then lib.boolToString value else toString value)
            }"
          ) (if backup.rcloneOptions == null then { } else backup.rcloneOptions)
        )}
        exec rustic "$@"
      '';
    };

  backupService =
    name: backup:
    let
      filesFrom = "/run/rustic-backups-${name}/includes";
      staticFiles = backup.paths != null && backup.paths != [ ];
      fileBackup = staticFiles || backup.dynamicFilesFrom != null;
      commandBackup = backup.command != [ ];
      doBackup = fileBackup || commandBackup;
      excludeFile = pkgs.writeText "rustic-${name}-exclude-patterns" (lib.concatLines backup.exclude);
      excludeArgs = lib.optional (backup.exclude != [ ]) "--glob-file=${excludeFile}";
      initArgs = lib.optionals backup.initialize [
        "--init"
        "--set-version"
        (toString backup.repositoryVersion)
      ];
      backupArgs = lib.concatStringsSep " " (
        [ (lib.escapeShellArgs (initArgs ++ excludeArgs)) ] ++ backup.extraBackupArgs
      );
      forgetArgs = lib.concatLists (
        lib.mapAttrsToList (
          option: value:
          if lib.isBool value then
            lib.optional value "--${option}"
          else
            [
              "--${option}"
              (toString value)
            ]
        ) backup.forgetOptions
      );
      forgetCommand = lib.optionalString (
        backup.forgetOptions != { }
      ) "run_rustic forget --prune ${lib.escapeShellArgs forgetArgs}\n";
      checkCommand = lib.optionalString backup.runCheck "run_rustic check\n";
      fileBackupCommand = ''
        mapfile -t backupSources < ${lib.escapeShellArg filesFrom}
        if ((''${#backupSources[@]} > 0)); then
          run_rustic backup ${backupArgs} -- "''${backupSources[@]}"
        fi
      '';
      commandBackupCommand = ''
        run_rustic backup ${backupArgs} --stdin-command ${lib.escapeShellArg (lib.escapeShellArgs backup.command)}
      '';
      runRustic =
        if backup.inhibitsSleep then
          ''
            run_rustic() {
              systemd-inhibit --mode=block --what=sleep --who=rustic --why=${lib.escapeShellArg "Scheduled Rustic backup ${name}"} rustic "$@"
            }
          ''
        else
          ''
            run_rustic() { rustic "$@"; }
          '';
      backupScript = pkgs.writeShellApplication {
        name = "rustic-backups-${name}";
        runtimeInputs = [
          pkgs.rustic
          pkgs.rclone
          pkgs.systemd
        ];
        text = ''
          ${lib.optionalString (backup.repositoryFile != null) ''
            RUSTIC_REPOSITORY="$(< ${lib.escapeShellArg (toString backup.repositoryFile)})"
            export RUSTIC_REPOSITORY
          ''}
          ${runRustic}
          ${lib.optionalString doBackup (if commandBackup then commandBackupCommand else fileBackupCommand)}
          ${forgetCommand}
          ${checkCommand}
        '';
      };
      environment =
        lib.optionalAttrs (backup.passwordFile != null) {
          RUSTIC_PASSWORD_FILE = backup.passwordFile;
        }
        // lib.optionalAttrs (backup.repository != null) {
          RUSTIC_REPOSITORY = backup.repository;
        }
        // lib.optionalAttrs (!backup.noCache) {
          RUSTIC_CACHE_DIR = "/var/cache/rustic-backups-${name}";
        }
        // lib.optionalAttrs (backup.rcloneConfigFile != null) {
          RCLONE_CONFIG = backup.rcloneConfigFile;
        }
        // lib.optionalAttrs (backup.rcloneOptions != null) (
          lib.mapAttrs' (
            option: value:
            lib.nameValuePair ("RCLONE_" + lib.toUpper (builtins.replaceStrings [ "-" ] [ "_" ] option)) (
              if lib.isBool value then lib.boolToString value else toString value
            )
          ) backup.rcloneOptions
        );
    in
    lib.nameValuePair "rustic-backups-${name}" (
      {
        inherit environment;
        path = [
          pkgs.rclone
          pkgs.openssh
        ];
        restartIfChanged = false;
        wants = [ "network-online.target" ];
        after = [
          "network-online.target"
        ]
        ++ lib.optional (name == "koofr") "rustic-backups-borgbase.service";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe backupScript;
          User = backup.user;
          RuntimeDirectory = "rustic-backups-${name}";
          PrivateTmp = true;
        }
        // lib.optionalAttrs (!backup.noCache) {
          CacheDirectory = "rustic-backups-${name}";
          CacheDirectoryMode = "0700";
        }
        // lib.optionalAttrs (backup.environmentFile != null) {
          EnvironmentFile = backup.environmentFile;
        };
      }
      // lib.optionalAttrs (doBackup || backup.backupPrepareCommand != null) {
        preStart = ''
          ${lib.optionalString (backup.backupPrepareCommand != null) backup.backupPrepareCommand}
          ${lib.optionalString fileBackup ''
            : > ${lib.escapeShellArg filesFrom}
            ${lib.optionalString staticFiles ''
              ${pkgs.writeText "rustic-${name}-static-paths" (lib.concatLines backup.paths)} >> ${lib.escapeShellArg filesFrom}
            ''}
            ${lib.optionalString (backup.dynamicFilesFrom != null) ''
              ${pkgs.writeScript "rustic-${name}-dynamic-files" backup.dynamicFilesFrom} >> ${lib.escapeShellArg filesFrom}
            ''}
          ''}
        '';
      }
      // lib.optionalAttrs (doBackup || backup.backupCleanupCommand != null) {
        postStop = ''
          ${lib.optionalString (backup.backupCleanupCommand != null) backup.backupCleanupCommand}
          ${lib.optionalString fileBackup "rm -f ${lib.escapeShellArg filesFrom}"}
        '';
      }
    );
in
{
  imports = [ ./koofr/restic.nix ];

  options.services.rustic.backups = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule backupModule);
    default = { };
    description = "Scheduled backups and retention policies managed by Rustic.";
  };

  config = {
    assertions = lib.flatten (
      lib.mapAttrsToList (
        name: backup:
        let
          hasRepository = backup.repository != null;
          hasRepositoryFile = backup.repositoryFile != null;
          hasEnvironmentFile = backup.environmentFile != null;
          hasFileSources = (backup.paths != null && backup.paths != [ ]) || backup.dynamicFilesFrom != null;
          hasCommandSource = backup.command != [ ];
          hasBackupSource = hasFileSources || hasCommandSource;
        in
        [
          {
            assertion = (if hasRepository then 1 else 0) + (if hasRepositoryFile then 1 else 0) <= 1;
            message = "services.rustic.backups.${name}: set at most one of repository and repositoryFile";
          }
          {
            assertion = hasEnvironmentFile || (hasRepository != hasRepositoryFile);
            message = "services.rustic.backups.${name}: set a repository or repositoryFile unless environmentFile supplies it";
          }
          {
            assertion = !(hasFileSources && hasCommandSource);
            message = "services.rustic.backups.${name}: cannot combine file and command backups";
          }
          {
            assertion = backup.passwordFile != null || hasEnvironmentFile;
            message = "services.rustic.backups.${name}: passwordFile or environmentFile must provide Rustic credentials";
          }
          {
            assertion =
              (hasRepository || hasRepositoryFile || hasEnvironmentFile)
              && (!backup.initialize || hasBackupSource);
            message = "services.rustic.backups.${name}: a repository and backup source are required when initialize is enabled";
          }
        ]
      ) backupProfiles
    );

    systemd.services = lib.mapAttrs' backupService backupProfiles;
    systemd.timers = lib.mapAttrs' (
      name: backup:
      lib.nameValuePair "rustic-backups-${name}" {
        wantedBy = [ "timers.target" ];
        inherit (backup) timerConfig;
        unitConfig.X-OnlyManualStart = true;
      }
    ) (lib.filterAttrs (_: backup: backup.timerConfig != null) backupProfiles);

    services.rustic.backups.koofr = {
      inherit (config.services.rustic.backups.borgbase)
        paths
        exclude
        dynamicFilesFrom
        command
        backupPrepareCommand
        backupCleanupCommand
        extraBackupArgs
        ;
      timerConfig = {
        OnCalendar = "05:00:00";
        RandomizedDelaySec = "1h";
        Persistent = true;
      };
    };

    services.rustic.backups.borgbase = {
      initialize = true;
      repositoryVersion = 2;
      timerConfig = lib.mkDefault {
        OnCalendar = "03:00:00";
        RandomizedDelaySec = "30min";
      };
      passwordFile = pwFile;
      repositoryFile = repoFile;
      forgetOptions = {
        keep-daily = 3;
        keep-weekly = 2;
      };
    };

    sops.secrets."restic/RESTIC_PASSWORD".restartUnits = [
      "rustic-backups-borgbase.service"
      "rustic-backups-koofr.service"
    ];
    sops.secrets."restic/RESTIC_REPOSITORY".restartUnits = [ "rustic-backups-borgbase.service" ];

    environment.systemPackages = [
      pkgs.rustic
      pkgs.sqlite
      rusticRestore
      rusticRestorePostgres
      rusticRestoreAll
      rrustic
    ]
    ++ lib.mapAttrsToList backupWrapper (
      lib.filterAttrs (_: backup: backup.createWrapper) backupProfiles
    );
  };
}
