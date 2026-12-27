{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.networking) fqdn domain;
  media = import ./_media.nix {
    inherit domain;
    useWidgetSubpaths = false;
  };
in
{
  users.users.homepage-machine = {
    isSystemUser = true;
    group = "homepage-machine";
  };
  users.groups.homepage-machine = { };

  sops.secrets = {
    "media/sonarr_api_key".sopsFile = config.sops-file.namespace "media";
    "media/radarr_api_key".sopsFile = config.sops-file.namespace "media";
    "media/prowlarr_api_key".sopsFile = config.sops-file.namespace "media";
    "media/lidarr_api_key".sopsFile = config.sops-file.namespace "media";
    "media/jellyseerr_api_key".sopsFile = config.sops-file.namespace "media";
    "media/jellyfin_api_key".sopsFile = config.sops-file.namespace "media";
  };

  # Use a manual systemd service because the homepage-machine module only supports one instance
  systemd.services.homepage-machine = {
    after = [ "network.target" ];
    wantedBy = [ "multi-user.target" ];
    unitConfig.StartLimitIntervalSec = 0;

    # Switch to DynamicUser and systemd-managed State/Cache directories so systemd
    # creates and owns the runtime directories without manual chown.
    serviceConfig = {
      Type = "simple";
      DynamicUser = "true";
      StateDirectory = "homepage-machine";
      CacheDirectory = "homepage-machine";
      Restart = "always";
      RestartSec = "5s";
      User = "homepage-machine";
      Group = "homepage-machine";
      ExecStart = "${pkgs.homepage-dashboard}/bin/homepage";
      WorkingDirectory = "/var/lib/homepage-machine";
      Environment = [
        "PORT=${toString config.ports.homepage-machine}"
        "HOMEPAGE_CONFIG_DIR=/var/lib/homepage-machine"
        "HOMEPAGE_BASEPATH=/home/"
        "HOMEPAGE_ALLOWED_HOSTS=*"
      ];
      EnvironmentFile = [
        "-/var/lib/homepage/jellyfin.env"
        config.sops.templates."homepage-machine.env".path
      ];
    };
  };

  sops.templates."homepage-machine.env" = {
    content = ''
      HOMEPAGE_VAR_SONARR_KEY=${config.sops.placeholder."media/sonarr_api_key"}
      HOMEPAGE_VAR_RADARR_KEY=${config.sops.placeholder."media/radarr_api_key"}
      HOMEPAGE_VAR_PROWLARR_KEY=${config.sops.placeholder."media/prowlarr_api_key"}
      HOMEPAGE_VAR_LIDARR_KEY=${config.sops.placeholder."media/lidarr_api_key"}
      HOMEPAGE_VAR_JELLYSEERR_KEY=${config.sops.placeholder."media/jellyseerr_api_key"}
      HOMEPAGE_VAR_JELLYFIN_GENERATED_KEY=${config.sops.placeholder."media/jellyfin_api_key"}
      HOMEPAGE_VAR_PASSWORD=${config.sops.placeholder."password"}
      HOMEPAGE_VAR_GRAFANA_PASSWORD=${config.sops.placeholder."password"}
      HOMEPAGE_ALLOWED_HOSTS="*"
    '';
  };

  environment.etc."homepage-machine/settings.yaml".text = lib.generators.toYAML { } {
    title = "${config.networking.hostName} Dashboard";
    base = "https://${fqdn}/home/";
    language = "zh-Hans";
    background = {
      image = "https://images.unsplash.com/photo-1502790671504-542ad42d5189?auto=format&fit=crop&w=2560&q=80";
      blur = "sm";
      saturate = 50;
      brightness = 50;
    };
  };

  environment.etc."homepage-machine/services.yaml".text = lib.generators.toYAML { } [
    {
      "Media" = [
        media.jellyfin
        media.jellyseerr
        media.sonarr
        media.radarr
        media.prowlarr
        media.lidarr
        {
          "Bazarr" = {
            href = "https://bazarr.${domain}";
            icon = "bazarr.png";
            description = "Subtitles";
          };
        }
        media.qBittorrent
        {
          "Vertex" = {
            href = "https://vertex.${domain}";
            icon = "vertex.png";
            description = "PT Manager";
          };
        }
        {
          "Autobrr" = {
            href = "https://autobrr.${domain}";
            icon = "autobrr.png";
            description = "Auto Downloader";
          };
        }
      ];
    }
    {
      "System" = [
        {
          "Traefik" = {
            href = "/dashboard/";
            icon = "traefik.png";
            description = "Reverse Proxy";
          };
        }
        {
          "PostgreSQL" = {
            icon = "postgresql.png";
            description = "Database";
          };
        }
        {
          "Syncthing" = {
            href = "/syncthing/";
            icon = "syncthing.png";
            description = "File Sync";
          };
        }
      ];
    }
  ];

  environment.etc."homepage-machine/widgets.yaml".text = lib.generators.toYAML { } [
    {
      resources = {
        cpu = true;
        disk = "/";
        memory = true;
        uptime = true;
        network = true;
        expanded = true;
      };
    }
    {
      datetime = {
        format = {
          timeStyle = "short";
        };
      };
    }
  ];

  services.traefik.proxies.homepage-machine = {
    rule = "Host(`${fqdn}`) && (Path(`/home`) || PathPrefix(`/home/`))";
    target = "http://127.0.0.1:${toString config.ports.homepage-machine}";
    priority = 50;
    middlewares = [ "strip-prefix" ];
  };

  services.traefik.proxies.homepage-machine-assets = {
    rule = "Host(`${fqdn}`) && (PathPrefix(`/home/_next`) || PathPrefix(`/_next`) || PathPrefix(`/home/images`) || PathPrefix(`/images`) || PathPrefix(`/home/api/config`) || PathPrefix(`/api/config`) || PathPrefix(`/home/icons`) || PathPrefix(`/icons`) || PathPrefix(`/home/site.webmanifest`) || PathPrefix(`/site.webmanifest`))";
    target = "http://127.0.0.1:${toString config.ports.homepage-machine}";
    priority = 50;
  };

}
