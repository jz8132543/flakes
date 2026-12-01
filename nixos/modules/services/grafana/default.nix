{
  config,
  lib,
  pkgs,
  ...
}:
let
  domain = "dash.${config.networking.domain}";
  hostsDashboard =
    let
      dashboard = builtins.fromJSON (builtins.readFile ./grafana-dashboards/hosts.json);
    in
    dashboard
    // {
      templating = dashboard.templating // {
        list = [
          {
            current = {
              text = [ "All" ];
              value = [ "$__all" ];
            };
            includeAll = true;
            allValue = ".*";
            datasource = {
              type = "prometheus";
              uid = "prometheus-default";
            };
            multi = true;
            name = "hosts";
            options = [ ];
            query = "label_values(up{job=\"node\"}, instance)";
            refresh = 1;
            regex = "";
            sort = 1;
            type = "query";
          }
        ];
      };
    };

  # dn42-topology.json 与 hosts.json 共用同一份 Material ECharts 拓扑面板（视图 A），
  # 在此从 hosts.json 单一数据源注入，避免两份 JSON 重复维护；
  # nodeGraph（视图 B）保留 JSON 原生的 Layered/Force/Grid 布局能力。
  topologyDashboard =
    let
      base = builtins.fromJSON (builtins.readFile ./grafana-dashboards/dn42-topology.json);
      echartsPanel =
        let
          sourcePanels =
            (builtins.fromJSON (builtins.readFile ./grafana-dashboards/hosts.json)).panels or [ ];
          found = lib.findFirst (p: (p.type or "") == "volkovlabs-echarts-panel") null sourcePanels;
        in
        if found == null then
          null
        else
          found
          // {
            id = 301;
            gridPos = {
              h = 16;
              w = 24;
              x = 0;
              y = 23;
            };
          };
      # 将 nodeGraph (y=5..23) 之后的面板整体下移 16 行，为 ECharts 视图腾出空间
      shiftedPanels =
        if echartsPanel == null then
          base.panels
        else
          map (
            p:
            if (p.gridPos.y or 0) >= 23 then
              p
              // {
                gridPos = (p.gridPos or { }) // {
                  y = (p.gridPos.y or 0) + 16;
                };
              }
            else
              p
          ) base.panels;
    in
    base
    // {
      panels = shiftedPanels ++ lib.optionals (echartsPanel != null) [ echartsPanel ];
    };
  networkQualityDashboard = {
    annotations.list = [
      {
        builtIn = 1;
        datasource = {
          type = "datasource";
          uid = "grafana";
        };
        enable = true;
        hide = true;
        iconColor = "rgba(0, 211, 255, 1)";
        name = "Annotations & Alerts";
        type = "dashboard";
      }
    ];
    description = "TCP connect latency and failure ratio from each monitored node to Shanxi carrier endpoints.";
    editable = true;
    graphTooltip = 1;
    panels = [
      {
        collapsed = false;
        gridPos = {
          h = 1;
          w = 24;
          x = 0;
          y = 0;
        };
        id = 1;
        panels = [
          {
            datasource = {
              type = "prometheus";
              uid = "prometheus-default";
            };
            fieldConfig.defaults = {
              color.mode = "palette-classic";
              custom = {
                drawStyle = "line";
                lineInterpolation = "smooth";
                lineWidth = 2;
                showPoints = "never";
              };
              unit = "ms";
            };
            gridPos = {
              h = 9;
              w = 12;
              x = 0;
              y = 1;
            };
            id = 2;
            options = {
              legend = {
                displayMode = "list";
                placement = "bottom";
                showLegend = true;
              };
              tooltip = {
                mode = "multi";
                sort = "desc";
              };
            };
            targets = [
              {
                editorMode = "code";
                expr = ''network_quality_tcp_connect_latency_seconds{host="$host"} * 1000'';
                legendFormat = "{{isp}} / {{family}}";
                refId = "A";
              }
            ];
            title = "TCP 建连延迟";
            type = "timeseries";
          }
          {
            datasource = {
              type = "prometheus";
              uid = "prometheus-default";
            };
            fieldConfig.defaults = {
              color.mode = "thresholds";
              custom = {
                align = "auto";
                cellOptions.type = "color-background";
                inspect = false;
              };
              max = 1;
              min = 0;
              thresholds = {
                mode = "absolute";
                steps = [
                  { color = "green"; }
                  {
                    color = "yellow";
                    value = 0.01;
                  }
                  {
                    color = "red";
                    value = 0.1;
                  }
                ];
              };
              unit = "percentunit";
            };
            gridPos = {
              h = 9;
              w = 5;
              x = 12;
              y = 1;
            };
            id = 3;
            options = {
              cellHeight = "sm";
              showHeader = true;
            };
            targets = [
              {
                editorMode = "code";
                expr = ''network_quality_tcp_connect_failure_ratio{host="$host"}'';
                format = "table";
                instant = true;
                refId = "A";
              }
            ];
            title = "TCP 失败率";
            type = "table";
          }
          {
            datasource = {
              type = "prometheus";
              uid = "prometheus-default";
            };
            description = "线路来自本机到山西目标的出向 TCP/UDP traceroute；不是目标到本机的回程测量。";
            fieldConfig.defaults = {
              color.mode = "thresholds";
              custom = {
                align = "auto";
                cellOptions.type = "color-background";
                inspect = false;
              };
              thresholds = {
                mode = "absolute";
                steps = [
                  { color = "green"; }
                ];
              };
            };
            gridPos = {
              h = 9;
              w = 7;
              x = 17;
              y = 1;
            };
            id = 4;
            options = {
              cellHeight = "sm";
              showHeader = true;
            };
            targets = [
              {
                editorMode = "code";
                expr = ''network_quality_route_info{host="$host"}'';
                format = "table";
                instant = true;
                refId = "A";
              }
            ];
            title = "出向线路分类（TCP / UDP）";
            type = "table";
          }
        ];
        repeat = "host";
        repeatDirection = "v";
        title = "$host";
        type = "row";
      }
    ];
    refresh = "30s";
    schemaVersion = 39;
    tags = [
      "network"
      "tcp"
      "quality"
    ];
    templating.list = [
      {
        current = {
          text = "All";
          value = "$__all";
        };
        datasource = {
          type = "prometheus";
          uid = "prometheus-default";
        };
        definition = "label_values(network_quality_probe_scrape_success, host)";
        includeAll = true;
        allValue = ".*";
        label = "Probe node";
        name = "host";
        options = [ ];
        query = {
          query = "label_values(network_quality_probe_scrape_success, host)";
          refId = "Prometheus-host-Variable-Query";
        };
        refresh = 1;
        sort = 1;
        type = "query";
      }
    ];
    time = {
      from = "now-24h";
      to = "now";
    };
    title = "Network Quality - Shanxi ISPs";
    uid = "network-quality-shanxi";
    version = 1;
  };
  dashboardsDir = pkgs.runCommand "grafana-dashboards" { } ''
        mkdir -p "$out"
        cp ${./grafana-dashboards/blackbox-exporter.json} "$out/blackbox-exporter.json"
        cat > "$out/dn42-topology.json" <<'EOF'
    ${builtins.toJSON topologyDashboard}
    EOF
        cp ${./grafana-dashboards/infrastructure.json} "$out/infrastructure.json"
        cp ${./grafana-dashboards/node-exporter-full.json} "$out/node-exporter-full.json"
        cat > "$out/network-quality.json" <<'EOF'
    ${builtins.toJSON networkQualityDashboard}
    EOF
        cp ${./grafana-dashboards/postgresql.json} "$out/postgresql.json"
        cp ${./grafana-dashboards/services.json} "$out/services.json"
        cp ${./grafana-dashboards/traefik.json} "$out/traefik.json"
        cat > "$out/hosts.json" <<'EOF'
    ${builtins.toJSON hostsDashboard}
    EOF
  '';
in
{
  sops.secrets = {
    "grafana/secret_key" = {
      owner = "grafana";
    };
    "password" = {
      mode = "0444";
    };
  };

  services.grafana = {
    enable = true;
    settings = {
      server = {
        http_addr = "127.0.0.1";
        http_port = config.ports.grafana;
        inherit domain;
        root_url = "https://${domain}/";
        enforce_domain = true;
      };
      security = {
        admin_user = "i";
        admin_email = "i@dora.im";
        secret_key = "$__file{${config.sops.secrets."grafana/secret_key".path}}";
        admin_password = "$__file{${config.sops.secrets."password".path}}";
        cookie_secure = true;
      };
      users = {
        default_theme = "system";
        allow_sign_up = false;
      };
      "auth.anonymous".enabled = false;
      analytics = {
        reporting_enabled = false;
        check_for_updates = false;
      };
      dashboards.default_home_dashboard_path = "${dashboardsDir}/hosts.json";
    };

    declarativePlugins = with pkgs.grafanaPlugins; [
      prometheus
      grafana-piechart-panel
      grafana-clock-panel
      volkovlabs-echarts-panel
    ];

    provision = {
      enable = true;
      datasources.settings = {
        apiVersion = 1;
        datasources = [
          {
            name = "Prometheus";
            type = "prometheus";
            access = "proxy";
            url = "http://127.0.0.1:${toString config.ports.victoriametrics}";
            uid = "prometheus-default";
            isDefault = true;
          }
        ];
      };
      dashboards.settings.providers = [
        {
          options.path = dashboardsDir;
        }
      ];
    };
  };

  services.traefik.proxies.grafana = {
    rule = "Host(`${domain}`)";
    target = "http://localhost:${toString config.ports.grafana}";
  };
}
