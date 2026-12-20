{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.koofr;
in
{
  options.services.koofr = {
    configFile = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default = "/run/koofr/rclone.conf";
      description = "Runtime-only rclone configuration shared by independently imported consumers.";
    };
    rcloneOptions = lib.mkOption {
      type = with lib.types; attrsOf (either str bool);
      default = { };
      description = "Conservative Koofr transport defaults; limits apply per process, not per account.";
    };
  };

  config = {
    services.koofr.rcloneOptions = {
      disable-http2 = lib.mkDefault true;
      tpslimit = lib.mkDefault "10";
      tpslimit-burst = lib.mkDefault "1";
      transfers = lib.mkDefault "4";
      checkers = lib.mkDefault "4";
    };
    users.groups.koofr.gid = lib.mkDefault 960;
    sops.secrets = lib.genAttrs [ "koofr/email" "koofr/password" ] (_: {
      restartUnits = [ "koofr-config.service" ];
    });

    # HM's rclone secret renderer passes secrets in argv and prints config update
    # output. Render locally instead, without authenticating or logging credentials.
    systemd.services.koofr-config = {
      description = "Render Koofr credentials for rclone";
      wantedBy = [ "multi-user.target" ];
      requires = lib.optional config.sops.useSystemdActivation "sops-install-secrets.service";
      after = lib.optional config.sops.useSystemdActivation "sops-install-secrets.service";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        Group = "koofr";
        RuntimeDirectory = "koofr";
        RuntimeDirectoryMode = "0750";
        UMask = "0027";
        LoadCredential = [
          "email:${config.sops.secrets."koofr/email".path}"
          "password:${config.sops.secrets."koofr/password".path}"
        ];
        ExecStart = "${pkgs.python3}/bin/python3 ${./scripts/render-config.py} ${pkgs.rclone}/bin/rclone ${cfg.configFile}";
        PrivateNetwork = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
      };
    };
  };
}
