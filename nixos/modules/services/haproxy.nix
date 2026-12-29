{
  config,
  lib,
  pkgs,
  nixosModules,
  ...
}:
let
  cfg = config.services.haproxy;
  metricsPort = config.ports.haproxy-metrics;
  ramMB = config.environment.networkTune.ram or null;
  autoMaxConnections = if ramMB == null then 4096 else lib.min 32768 (lib.max 1024 (ramMB * 4));
  haproxyConfig = pkgs.writeText "haproxy.conf" ''
    global
      stats socket /run/haproxy/haproxy.sock mode 660 expose-fd listeners level admin
    ${cfg.config}
  '';

  renderSections =
    kind: sections:
    lib.concatMapStringsSep "\n" (name: ''
      ${kind} ${name}
      ${lib.concatMapStringsSep "\n" (line: "  " + line) (lib.splitString "\n" sections.${name})}
    '') (lib.attrNames sections);

  metricsConfig = lib.optionalString cfg.stats.enable ''
    listen haproxy-metrics
      mode http
      bind ${cfg.stats.address}
      http-request use-service prometheus-exporter if { path /metrics }
      stats enable
      stats uri /stats
      stats refresh ${cfg.stats.refresh}
  '';
in
{
  imports = [
    nixosModules.services.acme
    ./haproxy-routes.nix
  ];

  # The native module accepts one raw config string. Keep that option generated
  # here so separate service modules can merge named sections safely.
  options.services.haproxy = {
    maxConnections = lib.mkOption {
      type = lib.types.ints.positive;
      default = autoMaxConnections;
      defaultText = lib.literalExpression "min 32768 (max 1024 (environment.networkTune.ram * 4))";
      description = "Maximum concurrent connections, sized from available memory.";
    };

    globalConfig = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = "Additional directives inside the native HAProxy global section.";
    };

    defaultsConfig = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = "Additional directives inside the native HAProxy defaults section.";
    };

    timeouts = {
      connect = lib.mkOption {
        type = lib.types.str;
        default = "4s";
        description = "HAProxy upstream connection timeout.";
      };
      client = lib.mkOption {
        type = lib.types.str;
        default = "15m";
        description = "HAProxy client inactivity timeout.";
      };
      server = lib.mkOption {
        type = lib.types.str;
        default = "15m";
        description = "HAProxy server inactivity timeout.";
      };
      tunnel = lib.mkOption {
        type = lib.types.str;
        default = "15m";
        description = "HAProxy tunnel inactivity timeout.";
      };
      httpRequest = lib.mkOption {
        type = lib.types.str;
        default = "10s";
        description = "HAProxy HTTP request header timeout.";
      };
      check = lib.mkOption {
        type = lib.types.str;
        default = "8s";
        description = "HAProxy health-check timeout.";
      };
      clientFin = lib.mkOption {
        type = lib.types.str;
        default = "15s";
        description = "HAProxy timeout for a client half-closed connection.";
      };
      serverFin = lib.mkOption {
        type = lib.types.str;
        default = "15s";
        description = "HAProxy timeout for a server half-closed connection.";
      };
    };

    frontends = lib.mkOption {
      type = lib.types.attrsOf lib.types.lines;
      default = { };
      description = "Named HAProxy frontend bodies without the section header, merged across modules.";
    };

    backends = lib.mkOption {
      type = lib.types.attrsOf lib.types.lines;
      default = { };
      description = "Named HAProxy backend bodies without the section header, merged across modules.";
    };

    listens = lib.mkOption {
      type = lib.types.attrsOf lib.types.lines;
      default = { };
      description = "Named HAProxy listen bodies without the section header, merged across modules.";
    };

    resolvers = lib.mkOption {
      type = lib.types.attrsOf lib.types.lines;
      default = { };
      description = "Named HAProxy DNS resolver sections, merged across modules.";
    };

    stats = {
      enable = lib.mkEnableOption "the loopback-only HAProxy stats and Prometheus endpoint";

      address = lib.mkOption {
        type = lib.types.str;
        default = "127.0.0.1:${toString metricsPort}";
        defaultText = lib.literalExpression "127.0.0.1:<ports.haproxy-metrics>";
        description = "Address for the local HAProxy stats and Prometheus endpoint.";
      };

      refresh = lib.mkOption {
        type = lib.types.str;
        default = "10s";
        description = "Refresh interval for the HAProxy stats page.";
      };
    };
  };

  config = {
    # NixOS prepends a user-level socket at this same path. Replace that
    # wrapper so the shared runtime socket is declared exactly once and can
    # serve administrative map updates.
    environment.etc."haproxy.cfg".source = lib.mkForce haproxyConfig;
    services.haproxy.stats.enable = lib.mkDefault true;

    services.haproxy = {
      enable = lib.mkDefault true;
      config = lib.mkForce ''
        log stdout format raw local0
        maxconn ${toString cfg.maxConnections}
        ${cfg.globalConfig}

        defaults
          log global
          mode tcp
          option dontlognull
          option redispatch
          option splice-auto
          default-server inter 15s fall 2 rise 3
          timeout connect ${cfg.timeouts.connect}
          timeout client ${cfg.timeouts.client}
          timeout server ${cfg.timeouts.server}
          timeout tunnel ${cfg.timeouts.tunnel}
          timeout http-request ${cfg.timeouts.httpRequest}
          timeout check ${cfg.timeouts.check}
          timeout client-fin ${cfg.timeouts.clientFin}
          timeout server-fin ${cfg.timeouts.serverFin}
        ${cfg.defaultsConfig}

        ${renderSections "resolvers" cfg.resolvers}
        ${renderSections "frontend" cfg.frontends}
        ${renderSections "backend" cfg.backends}
        ${renderSections "listen" cfg.listens}
        ${metricsConfig}
      '';
    };

    users.users.haproxy = lib.mkIf (cfg.user == "haproxy") {
      isSystemUser = lib.mkDefault true;
      group = lib.mkDefault cfg.group;
      extraGroups = lib.optionals (config.security.acme.certs ? main) [ "acme" ];
    };
    users.groups.haproxy = lib.mkIf (cfg.group == "haproxy") { };
    systemd.services.haproxy = {
      # The generated config is an external file, so make its contents part of
      # the unit's change detection as well as the /etc symlink update.
      restartTriggers = [ haproxyConfig ];
      reloadIfChanged = lib.mkDefault true;
      serviceConfig.LimitNOFILE = toString (cfg.maxConnections * 4);
    };

    assertions = [
      {
        assertion = !cfg.stats.enable || builtins.hasAttr "haproxy-metrics" config.ports;
        message = "HAProxy stats require a registered metrics port.";
      }
    ];
  };
}
