{
  config,
  lib,
  self,
  fra0Pkgs,
  ...
}:
{
  matrix-livekit-retired-test =
    let
      fra0 = config.flake.nixosConfigurations.fra0.config;
      sjc0 = config.flake.nixosConfigurations.sjc0.config;
    in
    assert !(fra0.services ? "matrix-rtc");
    assert !(fra0.systemd.services ? "matrix-rtc-livekit");
    assert !(fra0.systemd.services ? "matrix-rtc-jwt");
    assert !(fra0.systemd.services ? "livekit-suite-sfu");
    assert !(fra0.systemd.services ? "livekit-suite-turn");
    assert fra0.services.coturn.enable;
    assert fra0.services.matrix.turnHosts == [ "m" ];
    assert sjc0.services.nextcloud-talk-edge.enable;
    assert !(sjc0.systemd.services ? "livekit-suite-sfu");
    assert
      !(lib.hasInfix "org.matrix.msc4143.rtc_foci" (
        builtins.readFile ../../nixos/modules/services/doraim.nix
      ));
    fra0Pkgs.runCommand "matrix-livekit-retired-test" { } ''touch "$out"'';

  memos-retired-test =
    let
      fra0 = config.flake.nixosConfigurations.fra0.config;
      realm = builtins.fromJSON fra0.sops.templates."keycloak-realm-dora".content;
      bridge = builtins.readFile ../../nixos/modules/services/ai/mcp/lifeos-bridge.nix;
      keycloakReconcile = fra0.systemd.services.keycloak-ldap-reconcile.script;
    in
    assert !(fra0.systemd.services ? memos);
    assert !(fra0.services.traefik.proxies ? memos);
    assert !(fra0.ports ? memos);
    assert !(fra0.sops.secrets ? "memos/oidc_client_secret");
    assert !(lib.any (client: client.clientId == "memos") realm.clients);
    assert lib.all (table: lib.hasInfix "delete from ${table}" keycloakReconcile) [
      "client_attributes"
      "client_node_registrations"
      "protocol_mapper"
      "redirect_uris"
      "scope_mapping"
      "web_origins"
    ];
    assert lib.hasInfix "client_id = 'memos'" keycloakReconcile;
    assert !(lib.hasInfix "MEMOS_URL" bridge);
    assert !(lib.hasInfix "memos_list_recent" bridge);
    assert !(lib.hasInfix "memos_create_note" bridge);
    assert !(lib.elem "https://memos.dora.im" fra0.services.cluster-monitoring.server.publicEndpoints);
    assert !(lib.elem "memos" fra0.services.postgresql.ensureDatabases);
    fra0Pkgs.runCommand "memos-retired-test" { } ''touch "$out"'';

  cortendesk-cluster-test = import ../cortendesk-cluster-test.nix {
    pkgs = fra0Pkgs;
    configurations = config.flake.nixosConfigurations;
  };

  cortendesk-client-ws-test = import ../cortendesk-client-ws-test.nix { pkgs = fra0Pkgs; };

  cortendesk-network-test = import ../cortendesk-network-test.nix {
    pkgs = fra0Pkgs;
    configurations = config.flake.nixosConfigurations;
  };

  host-independence-test =
    let
      result = import ../ssh-host-independence-test.nix {
        inherit self lib;
        configurations = config.flake.nixosConfigurations;
      };
    in
    assert lib.assertMsg (
      result.sshArtifactsUnchanged && result.extensionControlUnchanged && result.systemToplevelsUnchanged
    ) "Adding a host inventory entry changed an existing system derivation.";
    fra0Pkgs.runCommand "host-independence-test" { result = builtins.toJSON result; } ''
      printf '%s\n' "$result" > "$out"
    '';

  grafana-runtime-hosts-test =
    fra0Pkgs.runCommand "grafana-runtime-hosts-test"
      {
        nativeBuildInputs = [ fra0Pkgs.python3 ];
        dashboard =
          config.flake.nixosConfigurations.fra0.config.services.grafana.settings.dashboards.default_home_dashboard_path;
      }
      ''
        python3 -c 'import json,os; v=json.load(open(os.environ["dashboard"]))["templating"]["list"][0]; assert v["type"] == "query"; assert v["query"] == "label_values(up{job=\"node\"}, instance)"; assert v["options"] == []; assert v["refresh"] == 1; assert v["datasource"]["uid"] == "prometheus-default"'
        touch "$out"
      '';
}
