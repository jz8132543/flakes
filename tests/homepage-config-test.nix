{ pkgs, configurations }:
let
  inherit (pkgs) lib;
  results = lib.genAttrs [ "arx8" "surface" ] (
    name:
    let
      cfg = configurations.${name}.config;
      homepage = cfg.services.homepage-dashboard;
      router = cfg.services.haproxy.proxies.homepage;
      fixture =
        (configurations.${name}.extendModules {
          modules = [
            {
              services.haproxy.proxies = {
                homepage-test-app = {
                  rule = "Host(`test.${cfg.networking.domain}`)";
                  target = "http://127.0.0.1:12345";
                  homepage = {
                    category = "Test";
                    title = "Test App";
                    widget = {
                      type = "customapi";
                      url = "http://127.0.0.1:12345";
                    };
                  };
                };
                homepage-test-path = {
                  rule = "Host(`${cfg.networking.fqdn}`) && PathPrefix(`/test-app`)";
                  target = "http://127.0.0.1:12346";
                  homepage = {
                    category = "Test";
                    title = "Path App";
                    href = "https://${cfg.networking.fqdn}/test-app/";
                  };
                };
                homepage-test-hidden = {
                  rule = "Host(`hidden.${cfg.networking.domain}`)";
                  target = "http://127.0.0.1:12347";
                  homepage = {
                    enable = false;
                    title = "Hidden App";
                  };
                };
                homepage-test-api = {
                  rule = "Host(`api.${cfg.networking.domain}`)";
                  target = "http://127.0.0.1:12348";
                };
              };
            }
          ];
        }).config;
      cards = lib.concatMap lib.attrValues fixture.services.homepage-dashboard.services;
      flatCards = lib.concatLists cards;
      findCard =
        title: (builtins.head (lib.filter (card: builtins.hasAttr title card) flatCards)).${title};
      localClients = [
        "localhost"
        "100.64.0.0/10"
        "fd7a:115c:a1e0::/48"
      ];
      checkStrata =
        service: title: port:
        let
          proxy = cfg.services.haproxy.proxies.${service};
        in
        proxy.middlewares == [ "auth" ]
        && proxy.homepage.category == "AI"
        && (findCard title).href == "http://${cfg.networking.hostName}.ts:${toString port}"
        && cfg.systemd.services.${service}.serviceConfig.IPAddressAllow == localClients;
    in
    assert homepage.enable;
    assert cfg.systemd.services ? homepage-dashboard;
    assert cfg.environment.etc ? "homepage-dashboard/services.yaml";
    assert homepage.listenPort == cfg.ports.homepage;
    assert !homepage.openFirewall;
    assert !(lib.elem cfg.ports.homepage cfg.networking.firewall.allowedTCPPorts);
    assert homepage.allowedHosts != "*";
    assert router.rule == "Host(`${cfg.networking.fqdn}`)";
    assert router.entryPoints == [ "https" ];
    assert cfg.security.acme.defaults.dnsProvider == "cloudflare";
    assert lib.elem "${cfg.networking.fqdn},127.0.0.1,::1" cfg.services.dnsmasq.settings.host-record;
    assert lib.hasInfix "backend route_homepage" cfg.services.haproxy.config;
    assert lib.hasInfix "default_backend ingress-tls-backend" cfg.services.haproxy.config;
    assert lib.elem cfg.networking.fqdn cfg.networking.hosts."::1";
    assert router.priority == 1;
    assert cfg.security.acme.certs.main.domain == "*.dora.im";
    assert (
      name != "arx8"
      || (
        !cfg.services.open-webui.enable
        && !(cfg.services.haproxy.proxies ? open-webui)
        && !(cfg.services.haproxy.proxies ? ollama-frontend)
      )
    );
    assert (
      !(cfg.services.haproxy.proxies ? mihomo-dashboard)
      || cfg.services.haproxy.proxies.mihomo-dashboard.homepage.category == "Network"
    );
    assert cfg.services.haproxy.proxies.mihomo-dashboard.target == "http://127.0.0.1:9090/ui/";
    assert
      cfg.services.haproxy.proxies.mihomo-dashboard.rule == "Host(`mihomo.${cfg.networking.domain}`)";
    assert cfg.services.haproxy.proxies.mihomo-dashboard.middlewares == [ "auth" ];
    assert (!(cfg.services.haproxy.proxies ? strata) || checkStrata "strata" "Strata" cfg.ports.strata);
    assert (
      name != "arx8"
      || checkStrata "strata-ultra" "Qwen4 Ultra" cfg.services.local-llm.settings.strataUltra.port
    );
    assert (findCard "Test App").href == "https://test.${cfg.networking.domain}";
    assert (findCard "Test App").widget.type == "customapi";
    assert (findCard "Mihomo Dashboard").href == "http://${cfg.networking.hostName}.ts:9090/ui/";
    assert (findCard "Linyaps").href == "https://store.linyaps.org.cn/";
    assert (
      name != "arx8"
      || (findCard "Paseo").href == "http://${cfg.networking.hostName}.ts:${toString cfg.ports.paseo}"
    );
    assert (
      name != "arx8"
      ||
        (findCard "llama-swap").href
        == "http://${cfg.networking.hostName}.ts:${toString cfg.services.llama-swap.port}"
    );
    assert (name != "arx8" || cfg.services.llama-swap.listenAddress == "0.0.0.0");
    assert (
      name != "arx8" || cfg.systemd.services.llama-swap.serviceConfig.IPAddressAllow == localClients
    );
    assert (
      !(cfg.services.keycloak.enable or false) || (findCard "Keycloak").href == "https://sso.dora.im"
    );
    assert (findCard "Path App").href == "https://${cfg.networking.fqdn}/test-app/";
    assert
      !lib.any (card: card ? homepage || card ? "Hidden App" || card ? "homepage-test-api") flatCards;
    {
      inherit (homepage) listenPort;
      inherit (router) rule priority;
    }
  );
  keycloakConfig = configurations.fra0.config;
  keycloakHaproxy = keycloakConfig.services.haproxy;
in
assert keycloakHaproxy.tcpProxies.ldaps.entryPoints == [ "ldaps" ];
assert keycloakHaproxy.tcpProxies.ldaps.target == "localhost:3389";
assert keycloakHaproxy.tcpProxies.ldaps.tls;
assert !(keycloakConfig.ports ? ldap);
pkgs.runCommand "homepage-config-test" { result = builtins.toJSON results; } ''
  printf '%s\n' "$result" > "$out"
''
