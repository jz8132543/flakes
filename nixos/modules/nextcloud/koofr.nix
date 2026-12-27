{
  config,
  lib,
  pkgs,
  ...
}:
{
  config = lib.mkIf config.services.nextcloud-cluster.core.enable {
    users.users.nextcloud.extraGroups = [ "koofr" ];

    # External storage is opened by PHP-FPM workers, not only by the setup OCC.
    systemd.services.phpfpm-nextcloud = {
      requires = [ "koofr-mount.service" ];
      after = [ "koofr-mount.service" ];
    };

    systemd.services.nextcloud-config-koofr = {
      description = "Configure private Koofr storage in Nextcloud";
      wantedBy = [ "multi-user.target" ];
      requires = [
        "nextcloud-setup.service"
        "koofr-mount.service"
      ]
      ++ lib.optional config.sops.useSystemdActivation "sops-install-secrets.service";
      after = [
        "nextcloud-setup.service"
        "koofr-mount.service"
      ]
      ++ lib.optional config.sops.useSystemdActivation "sops-install-secrets.service";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        User = "nextcloud";
        UMask = "0077";
        # OCC needs the setup unit's database/config credentials.
        LoadCredential = config.systemd.services.nextcloud-setup.serviceConfig.LoadCredential;
        ExecStart = "${pkgs.python3}/bin/python3 ${./scripts/configure-koofr.py} ${config.services.nextcloud.occ}/bin/nextcloud-occ";
        TimeoutStartSec = "5min";
        PrivateTmp = true;
        NoNewPrivileges = true;
      };
    };
  };
}
