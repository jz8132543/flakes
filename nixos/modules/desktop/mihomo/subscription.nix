{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.mihomo;
  inherit (cfg) subscription;
  inherit (import ./_shared.nix { inherit config lib pkgs; }) geoDataLinks;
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
    text = builtins.readFile ./scripts/mihomo-subscription.sh;
  };
  updateCommand = "${updater}/bin/mihomo-subscription-update";
  destination = lib.escapeShellArg (toString cfg.configFile);
  prerequisites = [
    "network-online.target"
    "sops-install-secrets.service"
    "mihomo-loop-prevention.service"
  ];
  commonServiceConfig = {
    Type = "oneshot";
    LoadCredential = "url:${subscription.urlFile}";
    RuntimeDirectoryMode = "0700";
    UMask = "0077";
    TimeoutStartSec = "10min";
    ExecStartPre = geoDataLinks ++ [
      "${pkgs.coreutils}/bin/ln -sf ${pkgs.dbip-country-lite.mmdb} /etc/mihomo/Country.mmdb"
    ];
    ProtectSystem = "strict";
    ProtectHome = true;
    PrivateTmp = true;
    NoNewPrivileges = true;
    ReadWritePaths = [ (builtins.dirOf cfg.configFile) ];
  };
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
      after = prerequisites;
      wants = prerequisites;
      before = [ "mihomo.service" ];
      serviceConfig = commonServiceConfig // {
        User = "root";
        Group = "root";
        RuntimeDirectory = "mihomo-subscription-bootstrap";
        ExecStart = "${updateCommand} bootstrap ${destination}";
        RemainAfterExit = true;
      };
    };

    systemd.services.mihomo-subscription-update = {
      description = "Update the Mihomo subscription";
      after = prerequisites ++ [ "mihomo-subscription-bootstrap.service" ];
      wants = prerequisites;
      serviceConfig = commonServiceConfig // {
        User = "mihomo";
        Group = "mihomo";
        RuntimeDirectory = "mihomo-subscription";
        ExecStart = "${updateCommand} fetch";
        # Only the atomic install and service restart need root privileges.
        ExecStartPost = "+${updateCommand} install ${destination}";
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
