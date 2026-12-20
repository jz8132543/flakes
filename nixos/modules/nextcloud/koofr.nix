{
  config,
  lib,
  pkgs,
  ...
}:
{
  config = lib.mkIf config.services.nextcloud-cluster.core.enable {
    sops.secrets =
      lib.genAttrs
        [
          "koofr/email"
          "koofr/password"
          "koofr/nextcloud_webdav_app_password"
        ]
        (_: {
          restartUnits = [ "nextcloud-config-koofr.service" ];
        });

    systemd.services.nextcloud-config-koofr = {
      description = "Configure private Koofr WebDAV storage in Nextcloud";
      wantedBy = [ "multi-user.target" ];
      requires = [
        "nextcloud-setup.service"
      ]
      ++ lib.optional config.sops.useSystemdActivation "sops-install-secrets.service";
      after = [
        "nextcloud-setup.service"
        "network-online.target"
      ]
      ++ lib.optional config.sops.useSystemdActivation "sops-install-secrets.service";
      wants = [ "network-online.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        User = "nextcloud";
        UMask = "0077";
        # occ inherits this directory, so include its own database/config secrets.
        LoadCredential = config.systemd.services.nextcloud-setup.serviceConfig.LoadCredential ++ [
          "koofr-email:${config.sops.secrets."koofr/email".path}"
          "koofr-webdav-app-password:${config.sops.secrets."koofr/nextcloud_webdav_app_password".path}"
        ];
        ExecStart = "${pkgs.python3}/bin/python3 ${./scripts/configure-koofr.py} ${config.services.nextcloud.occ}/bin/nextcloud-occ";
        TimeoutStartSec = "5min";
        PrivateTmp = true;
        NoNewPrivileges = true;
      };
    };
  };
}
