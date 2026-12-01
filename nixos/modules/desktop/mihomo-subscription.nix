{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.mihomo;
  inherit (cfg) subscription;
  updater = pkgs.writeShellApplication {
    name = "mihomo-subscription-update";
    runtimeInputs = [
      pkgs.curl
      pkgs.coreutils
      pkgs.diffutils
      cfg.package
      pkgs.systemd
    ];
    # The fork's executable is mihomo-smart, not mihomo, so the script cannot
    # rely on a PATH lookup of the upstream name.
    runtimeEnv.MIHOMO_BIN = lib.getExe cfg.package;
    runtimeEnv.MIHOMO_DATA_DIR = builtins.dirOf (toString cfg.configFile);
    text = builtins.readFile ./mihomo-subscription.sh;
  };
  geoDataLinks = [
    "${pkgs.coreutils}/bin/ln -sf ${pkgs.v2ray-geoip}/share/v2ray/geoip.dat /etc/mihomo/GeoIP.dat"
    "${pkgs.coreutils}/bin/ln -sf ${pkgs.v2ray-domain-list-community}/share/v2ray/geosite.dat /etc/mihomo/GeoSite.dat"
    "${pkgs.coreutils}/bin/ln -sf ${pkgs.dbip-country-lite.mmdb} /etc/mihomo/Country.mmdb"
  ];
in
{
  options.services.mihomo.subscription = {
    enable = lib.mkEnableOption "automatic full Mihomo subscription updates";
    urlFile = lib.mkOption {
      type = lib.types.path;
      description = "Runtime file containing the HTTPS subscription URL, including any secret token.";
    };
    interval = lib.mkOption {
      type = lib.types.str;
      default = "hourly";
      description = "Subscription update schedule in systemd OnCalendar syntax.";
    };
  };

  config = lib.mkIf (cfg.enable && subscription.enable) {
    system.build.mihomoSubscriptionUpdater = updater;
    assertions = [
      {
        assertion = !(lib.hasPrefix "/nix/store/" (toString cfg.configFile));
        message = "Mihomo subscription updates require a writable runtime configFile outside the Nix Store.";
      }
      {
        assertion = !(lib.hasPrefix "/nix/store/" (toString subscription.urlFile));
        message = "Mihomo subscription URLs must be supplied through a runtime secret file, not the Nix Store.";
      }
    ];

    systemd.services.mihomo = {
      requires = [ "mihomo-subscription-bootstrap.service" ];
      after = [ "mihomo-subscription-bootstrap.service" ];
    };

    # Load a valid subscription before mihomo.service snapshots config.yaml as
    # a systemd credential. This unit deliberately does not restart Mihomo.
    systemd.services.mihomo-subscription-bootstrap = {
      description = "Prepare a validated Mihomo subscription before startup";
      after = [
        "network-online.target"
        "sops-install-secrets.service"
        "mihomo-loop-prevention.service"
      ];
      wants = [
        "network-online.target"
        "sops-install-secrets.service"
        "mihomo-loop-prevention.service"
      ];
      before = [ "mihomo.service" ];
      serviceConfig = {
        Type = "oneshot";
        User = "root";
        Group = "root";
        LoadCredential = "url:${subscription.urlFile}";
        RuntimeDirectory = "mihomo-subscription-bootstrap";
        RuntimeDirectoryMode = "0700";
        UMask = "0077";
        TimeoutStartSec = "10min";
        ExecStartPre = geoDataLinks;
        ExecStart = "${updater}/bin/mihomo-subscription-update bootstrap ${lib.escapeShellArg (toString cfg.configFile)}";
        RemainAfterExit = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
        ReadWritePaths = [ (builtins.dirOf cfg.configFile) ];
      };
    };

    systemd.services.mihomo-subscription-update = {
      description = "Update the Mihomo subscription";
      after = [
        "network-online.target"
        "sops-install-secrets.service"
        "mihomo-loop-prevention.service"
        "mihomo-subscription-bootstrap.service"
      ];
      wants = [
        "network-online.target"
        "sops-install-secrets.service"
        "mihomo-loop-prevention.service"
      ];
      # GeoIP/GeoSite/ASN and the LightGBM model are provided by nixpkgs or by
      # mihomo-smart's own geo/lgbm auto-update; this service only manages the
      # subscription file, so no Geo paths or Python runtime are needed here.
      serviceConfig = {
        Type = "oneshot";
        User = "mihomo";
        Group = "mihomo";
        LoadCredential = "url:${subscription.urlFile}";
        RuntimeDirectory = "mihomo-subscription";
        RuntimeDirectoryMode = "0700";
        UMask = "0077";
        TimeoutStartSec = "10min";
        ExecStartPre = geoDataLinks;
        ExecStart = "${updater}/bin/mihomo-subscription-update fetch";
        # Only the atomic install and service restart need root privileges.
        ExecStartPost = "+${updater}/bin/mihomo-subscription-update install ${lib.escapeShellArg (toString cfg.configFile)}";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
        ReadWritePaths = [ (builtins.dirOf cfg.configFile) ];
      };
    };
    systemd.timers.mihomo-subscription-update = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "2min";
        OnCalendar = subscription.interval;
        RandomizedDelaySec = "1min";
        Persistent = true;
      };
    };
  };
}
