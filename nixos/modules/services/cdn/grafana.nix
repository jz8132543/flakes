{ lib, pkgs, ... }:
let
  dashboard = pkgs.runCommand "cdn-haproxy-dashboard" { } ''
    mkdir -p "$out"
    cp ${./dashboard.json} "$out/cdn-haproxy.json"
  '';
in
{
  services.grafana.provision.dashboards.settings.providers = lib.mkAfter [
    {
      name = "CDN";
      orgId = 1;
      folder = "CDN";
      type = "file";
      disableDeletion = true;
      editable = false;
      options.path = dashboard;
    }
  ];
}
