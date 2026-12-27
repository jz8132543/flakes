{
  config,
  pkgs,
  nixosModules,
  lib,
  ...
}:
with lib;
{
  imports = [ nixosModules.services.acme ];

  options.services.traefik = {
    proxies = mkOption {
      default = { };
      description = "Simple reverse proxy configuration defining both router and service.";
      type = types.attrsOf (
        types.submodule (
          { ... }:
          {
            options = {
              rule = mkOption {
                type = types.str;
                description = "Traefik router rule.";
              };
              target = mkOption {
                type = types.str;
                description = "Target URL for the service.";
              };
              middlewares = mkOption {
                type = types.listOf types.str;
                default = [ ];
                description = "List of middlewares for the router.";
              };
              priority = mkOption {
                type = types.nullOr types.int;
                default = null;
                description = "Priority for the router.";
              };
              entryPoints = mkOption {
                type = types.listOf types.str;
                default = [
                  "http"
                  "https"
                  "https-alt"
                ];
                description = "List of entrypoints for the router.";
              };
              homepage = {
                enable = mkOption {
                  type = types.bool;
                  default = true;
                  description = "Include this HTTP service in the desktop Homepage dashboard.";
                };
                title = mkOption {
                  type = types.nullOr types.str;
                  default = null;
                  description = "Optional display title in Homepage.";
                };
                category = mkOption {
                  type = types.nullOr types.str;
                  default = null;
                  description = "Homepage category; only proxies with a category are included.";
                };
                href = mkOption {
                  type = types.nullOr types.str;
                  default = null;
                  description = "Optional Homepage link override for path-based or nonstandard routes.";
                };
                icon = mkOption {
                  type = types.nullOr types.str;
                  default = null;
                  description = "Optional Homepage icon name or URL.";
                };
                description = mkOption {
                  type = types.nullOr types.str;
                  default = null;
                  description = "Optional Homepage service description.";
                };
                widget = mkOption {
                  type = types.nullOr types.attrs;
                  default = null;
                  description = "Optional Homepage widget configuration owned by the service module.";
                };
              };
            };
          }
        )
      );
    };
    tcpProxies = mkOption {
      default = { };
      description = "Simple TCP reverse proxy configuration.";
      type = types.attrsOf (
        types.submodule (
          { ... }:
          {
            options = {
              rule = mkOption {
                type = types.str;
                default = "HostSNI(`*`)";
              };
              target = mkOption {
                type = types.str;
                description = "Target address (host:port).";
              };
              entryPoints = mkOption {
                type = types.listOf types.str;
                description = "List of entrypoints.";
              };
              priority = mkOption {
                type = types.nullOr types.int;
                default = null;
                description = "Router priority.";
              };
              tls = mkOption {
                type = types.bool;
                default = false;
              };
              passthrough = mkOption {
                type = types.bool;
                default = false;
                description = "Whether to pass through TLS without terminating.";
              };
              tlsOptions = mkOption {
                type = types.nullOr types.str;
                default = null;
                description = "Reference to a tls option (e.g. for ALPN)";
              };
            };
          }
        )
      );
    };
    udpProxies = mkOption {
      default = { };
      description = "Simple UDP reverse proxy configuration.";
      type = types.attrsOf (
        types.submodule (
          { ... }:
          {
            options = {
              target = mkOption {
                type = types.str;
                description = "Target address (host:port).";
              };
              entryPoints = mkOption {
                type = types.listOf types.str;
                description = "List of UDP entrypoints.";
              };
            };
          }
        )
      );
    };
  };

  config = {
    users.groups.traefik = { };
    users.users.traefik = {
      isSystemUser = true;
      group = "traefik";
      extraGroups = [ "acme" ];
    };
    networking.firewall.allowedTCPPorts = [
      80
      443
      8443
      853 # DoT
    ];
    services.nginx = {
      enable = true;
      defaultHTTPListenPort = config.ports.nginx;
      recommendedGzipSettings = true;
      recommendedOptimisation = true;
      recommendedProxySettings = true;
      # recommendedTlsSettings = true;
      # resolver.addresses = config.networking.nameservers;
      # sslDhparam = config.security.dhparams.params.nginx.path;
      clientMaxBodySize = "1000m";
      eventsConfig = ''
        worker_connections 4096;
        multi_accept on;
      '';
      appendConfig = ''
        worker_rlimit_nofile 65535;
      '';
      commonHttpConfig = ''
        # Add HSTS header with preloading to HTTPS requests.
        # Adding this header to HTTP requests is discouraged
        add_header_inherit merge;
        server_names_hash_bucket_size 128;
        proxy_headers_hash_max_size 1024;
        proxy_headers_hash_bucket_size 256;
        # client_max_body_size 0;
        add_header Strict-Transport-Security "max-age=31536000; includeSubDomains; preload" always;
        # Trust Traefik and common private networks
        set_real_ip_from  127.0.0.1;
        set_real_ip_from  10.0.0.0/8;
        set_real_ip_from  172.16.0.0/12;
        set_real_ip_from  192.168.0.0/16;
        real_ip_header    X-Forwarded-For;
        real_ip_recursive on;
      '';
    };
    services.traefik = {
      enable = true;
      staticConfigOptions = {
        entryPoints = {
          http = {
            address = ":80";
            forwardedHeaders.insecure = true;
            proxyProtocol.insecure = true;
            http.redirections.entryPoint = {
              to = "https";
              scheme = "https";
              permanent = false;
            };
            # asDefault = true;
          };
          https = {
            address = ":443";
            asDefault = true;
            forwardedHeaders.insecure = true;
            proxyProtocol.insecure = true;
            transport = {
              respondingTimeouts = {
                readTimeout = 180;
                # A total response deadline cuts off long-running SSE streams.
                writeTimeout = 0;
                idleTimeout = 180;
              };
            };
            http.tls = true;
            http3 = { };
          };
          https-alt = {
            # address = ":8443";
            address = ":${toString config.environment.altHTTPS}";
            # asDefault = true;
            forwardedHeaders.insecure = true;
            proxyProtocol.insecure = true;
            transport = {
              respondingTimeouts = {
                readTimeout = 180;
                writeTimeout = 0;
                idleTimeout = 180;
              };
            };
            http.tls = true;
            http3 = { };
          };
          dot = {
            address = ":853";
          };
          metrics = {
            address = "127.0.0.1:${toString config.ports.traefik-metrics}";
          };
        };
        ping = {
          # The systemd watchdog probes localhost without a public Host header.
          entryPoint = "metrics";
          manualRouting = false;
        };
        metrics = {
          prometheus = {
            addRoutersLabels = true;
            entryPoint = "metrics";
            manualRouting = false;
          };
        };
        api = {
          dashboard = true;
          disableDashboardAd = true;
          insecure = false;
        };
        serversTransport = {
          insecureSkipVerify = true;
        };
        certificatesResolvers.zerossl.acme = {
          email = "blackhole@dora.im";
          storage = "/var/lib/traefik/acme.json";
          keyType = "EC384";
          dnsChallenge = {
            provider = "cloudflare";
          };
        };
      };
      dynamicConfigOptions = {
        tls = {
          options = {
            # Go prefers the hybrid groups listed here, with classical groups retained for older clients.
            default.curvePreferences = [
              "X25519MLKEM768"
              "SecP384r1MLKEM1024"
              "SecP256r1MLKEM768"
              "X25519"
              "CurveP384"
              "CurveP256"
              "CurveP521"
            ];
            dot-tls = {
              alpnProtocols = [ "dot" ];
            };
          };
          certificates = [
            {
              certFile = "${config.security.acme.certs."main".directory}/fullchain.pem";
              keyFile = "${config.security.acme.certs."main".directory}/key.pem";
            }
          ];
          stores.default.defaultCertificate = {
            certFile = "${config.security.acme.certs."main".directory}/fullchain.pem";
            keyFile = "${config.security.acme.certs."main".directory}/key.pem";
          };
        };
        http = {
          middlewares.limit.buffering = {
            maxRequestBodyBytes = 4 * 1024 * 1024;
            maxResponseBodyBytes = 4 * 1024 * 1024;
          };
          routers = mkMerge [
            (mapAttrs (
              name: value:
              (filterAttrs (_n: v: v != null) {
                inherit (value)
                  rule
                  middlewares
                  priority
                  entryPoints
                  ;
                service = name;
                tls =
                  if name == "traffic-router-doh" then
                    { }
                  else if config.environment.isNAT then
                    null
                  else
                    { certResolver = "zerossl"; };
              })
            ) config.services.traefik.proxies)
            {
              ping = {
                rule = "Host(`${config.networking.fqdn}`) && Path(`/ping`)";
                service = "ping@internal";
                entryPoints = [
                  "http"
                  "https"
                  "https-alt"
                ];
              };
              traefik-dashboard = {
                rule = "Host(`${config.networking.fqdn}`) && PathPrefix(`/dashboard`)";
                service = "api@internal";
                entryPoints = [
                  "http"
                  "https"
                  "https-alt"
                ];
                middlewares = [ "auth" ];
                tls = if config.environment.isNAT then { } else { certResolver = "zerossl"; };
              };
            }
          ];
          services = mkIf (config.services.traefik.proxies != { }) (
            mapAttrs (_name: value: {
              loadBalancer.servers = [ { url = value.target; } ];
            }) config.services.traefik.proxies
          );
          middlewares = {
            auth.basicauth = {
              usersFile = config.sops.secrets."traefik/TRAEFIK_AUTH".path;
              removeHeader = true;
            };
            strip-prefix = {
              stripPrefixRegex.regex = [ "/[^/]+/" ];
            };
          };
        };
        tcp = mkIf (config.services.traefik.tcpProxies != { }) {
          routers = mapAttrs (
            name: value:
            (filterAttrs (_n: v: v != null) {
              inherit (value)
                rule
                entryPoints
                priority
                ;
              service = name;
              tls =
                if value.passthrough then
                  { passthrough = true; }
                else if value.tls then
                  (
                    let
                      base = if config.environment.isNAT then { } else { certResolver = "zerossl"; };
                    in
                    if value.tlsOptions != null then base // { options = value.tlsOptions; } else base
                  )
                else
                  null;
            })
          ) config.services.traefik.tcpProxies;
          services = mapAttrs (_name: value: {
            loadBalancer.servers = [ { address = value.target; } ];
          }) config.services.traefik.tcpProxies;
        };
        udp = mkIf (config.services.traefik.udpProxies != { }) {
          routers = mapAttrs (name: value: {
            inherit (value) entryPoints;
            service = name;
          }) config.services.traefik.udpProxies;
          services = mapAttrs (_name: value: {
            loadBalancer.servers = [ { address = value.target; } ];
          }) config.services.traefik.udpProxies;
        };
      };
    };

    systemd.services.traefik-certs-dumper = {
      after = [ "traefik.service" ];
      path = with pkgs; [ openssl ];
      wantedBy = [ "multi-user.target" ];

      description = "Dump certificates generated by traefik to a destination folder";
      serviceConfig =
        let
          traefikServiceConfig = config.systemd.services.traefik.serviceConfig or { };
          user = traefikServiceConfig.User or "traefik";
          group = traefikServiceConfig.Group or "traefik";
          certsPath = "/var/lib/traefik/acme.json";
          destination = "/var/lib/traefik-certs";
        in
        {
          User = user;
          Group = group;
          ExecStart = "${pkgs.traefik-certs-dumper}/bin/traefik-certs-dumper file --watch --domain-subdir=true --version v2 --source ${certsPath} --dest ${destination} --post-hook 'chmod -R +r ${destination}'";
          ExecStartPre = [
            "+${pkgs.coreutils}/bin/chown -R ${group}:${user} ${destination}"
            "+${pkgs.coreutils}/bin/chmod -R 0755 ${destination}"
          ];
          PermissionsStartOnly = true;
          LimitNOFILE = "1048576";
          PrivateTmp = "true";
          PrivateDevices = "true";
          ProtectHome = "true";
          ProtectSystem = "strict";
          StateDirectory = "traefik-certs";
        };
    };

    systemd.tmpfiles.rules = [
      "d '/var/lib/traefik' 0770 traefik traefik - -"
      "d '/var/lib/traefik/dynamic' 0770 traefik traefik - -"
      "d '/var/lib/traefik-certs' 0770 traefik traefik - -"
      "f '/var/lib/traefik/acme.json' 0600 traefik traefik - -"
    ];

    sops.secrets = {
      "traefik/cloudflare_token" = {
        sopsFile = config.sops-file.namespace "traefik";
        owner = "traefik";
      };
      "traefik/KID" = {
        sopsFile = config.sops-file.namespace "traefik";
        owner = "traefik";
      };
      "traefik/hmacEncoded" = {
        sopsFile = config.sops-file.namespace "traefik";
        owner = "traefik";
      };
      "traefik/TRAEFIK_AUTH" = {
        sopsFile = config.sops-file.namespace "traefik";
        owner = "traefik";
      };
    };
    systemd.services.traefik = {
      startLimitIntervalSec = lib.mkForce 600;
      startLimitBurst = lib.mkForce 3;
      serviceConfig = {
        # Start watchdog accounting only after Traefik sends READY=1.
        Type = lib.mkForce "notify";
        TimeoutStartSec = "5min";
        WatchdogSec = lib.mkForce "2min";
        RestartSec = "30s";
        EnvironmentFile = [
          config.sops.templates."traefik-env".path
        ];
      };
      unitConfig.Documentation = "https://doc.traefik.io/traefik/";
    };
    sops.templates.traefik-env.content = ''
      CLOUDFLARE_DNS_API_TOKEN=${config.sops.placeholder."traefik/cloudflare_token"}
      TRAEFIK_AUTH=${config.sops.placeholder."traefik/TRAEFIK_AUTH"}
      KID=${config.sops.placeholder."traefik/KID"}
      HMAC='${config.sops.placeholder."traefik/hmacEncoded"}'
    '';
  };
}
