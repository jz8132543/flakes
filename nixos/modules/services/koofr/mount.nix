{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.koofr.mount;
in
{
  imports = [ ./credentials.nix ];

  options.services.koofr.mount = {
    user = lib.mkOption {
      type = lib.types.str;
      default = "tippy";
      description = "Local user allowed to access the Koofr mount and rclone configuration.";
    };
    mountPoint = lib.mkOption {
      type = lib.types.str;
      default = "/mnt/koofr";
      description = "Mount point for the Koofr account's primary storage.";
    };
    options = lib.mkOption {
      type =
        with lib.types;
        attrsOf (oneOf [
          str
          bool
          int
        ]);
      default = { };
      description = "Overrides for rclone mount flags, including cache and transfer tuning.";
    };
  };

  config = {
    users.users.${cfg.user}.extraGroups = [ "koofr" ];
    programs.fuse = {
      enable = true;
      userAllowOther = true;
    };
    environment.systemPackages = [ pkgs.rclone ];
    environment.shellAliases.koofr = lib.escapeShellArgs (
      [
        "${pkgs.rclone}/bin/rclone"
        "--config"
        config.services.koofr.configFile
      ]
      ++ lib.cli.toCommandLineGNU { } config.services.koofr.rcloneOptions
    );
    systemd.tmpfiles.rules = [
      "d ${cfg.mountPoint} 0700 ${cfg.user} ${config.users.users.${cfg.user}.group} -"
    ];

    systemd.services.koofr-mount = {
      description = "Koofr cloud drive (persistent write-back cache)";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      requires = [ "koofr-config.service" ];
      after = [
        "network-online.target"
        "koofr-config.service"
      ];
      partOf = [ "koofr-config.service" ];
      unitConfig.RequiresMountsFor = [ "/var/lib/koofr-vfs" ];
      startLimitIntervalSec = 0;
      path = [
        "/run/wrappers"
        pkgs.fuse3
      ];
      serviceConfig = {
        Type = "notify";
        User = cfg.user;
        Group = config.users.users.${cfg.user}.group;
        SupplementaryGroups = [ "koofr" ];
        StateDirectory = "koofr-vfs";
        StateDirectoryMode = "0700";
        UMask = "0077";
        ExecStart = lib.escapeShellArgs (
          [
            "${pkgs.rclone}/bin/rclone"
            "mount"
            "koofr:"
            cfg.mountPoint
          ]
          ++ lib.cli.toCommandLineGNU { } (
            config.services.koofr.rcloneOptions
            // {
              config = config.services.koofr.configFile;
              cache-dir = "/var/lib/koofr-vfs";
              vfs-cache-mode = "full";
              vfs-cache-max-size = "10G";
              vfs-cache-min-free-space = "5G";
              vfs-cache-max-age = "72h";
              vfs-write-back = "5s";
              buffer-size = "16M";
              vfs-read-ahead = "128M";
              vfs-read-chunk-size = "32M";
              vfs-read-chunk-streams = 4;
              dir-cache-time = "5m";
              poll-interval = "0";
              # Permit root for local administration, but not other desktop users.
              allow-other = true;
              default-permissions = true;
              uid = config.users.users.${cfg.user}.uid;
              gid = config.users.groups.koofr.gid;
              dir-perms = "0770";
              file-perms = "0660";
              umask = "007";
              log-level = "NOTICE";
            }
            // cfg.options
          )
        );
        ExecStop = "/run/wrappers/bin/fusermount3 -u ${lib.escapeShellArg cfg.mountPoint}";
        Restart = "on-failure";
        RestartSec = "30s";
        TimeoutStartSec = "90s";
        TimeoutStopSec = "120s";
      };
    };
    # This is also the durable queue for uploads not yet acknowledged remotely.
    environment.global-persistence.directories = [ "/var/lib/koofr-vfs" ];
  };
}
