{ pkgs, configurations }:
let
  inherit (pkgs) lib;
  fra0 = configurations.fra0.config;
  cu = configurations.cu.config;
  cfg = fra0.services.cortendesk;
  server = cfg.package;
  backend = fra0.virtualisation.oci-containers.backend;
  container = fra0.virtualisation.oci-containers.containers.cortendesk;
  signal = fra0.systemd.services.rustdesk-signal;
  relay = cu.systemd.services.rustdesk-relay;
  python = pkgs.python3.withPackages (ps: [
    ps.cryptography
    ps.websockets
    ps.pynacl
  ]);
  legacy = ../nixos/modules/services/rustdesk-server;
  source = ../nixos/modules/services/cortendesk;
in
assert fra0.services.rustdesk-server.signal.enable;
assert !fra0.services.rustdesk-server.relay.enable;
assert !cu.services.rustdesk-server.signal.enable;
assert cu.services.rustdesk-server.relay.enable;
assert cu.services.cortendesk.package == server;
assert server.version == "1.5.1";
assert !(fra0.systemd.services ? rustdesk-api);
assert !(fra0.systemd.services ? rustdesk-relay);
assert !(cu.systemd.services ? rustdesk-signal);
assert !(cu.virtualisation.oci-containers.containers ? cortendesk);
assert !(cu.sops.secrets ? "cortendesk/server_private_key");
assert !(cu.sops.secrets ? "cortendesk/server_secret");
assert !(fra0.sops.secrets ? "rustdesk/api_jwt_key");
assert
  relay.serviceConfig.LoadCredential
  == [ "public-key:${cu.sops.secrets."cortendesk/server_public_key".path}" ];
assert lib.all
  (
    name:
    let
      host = configurations.${name}.config;
    in
    host.sops.secrets."cortendesk/server_public_key".sopsFile == host.sops-file.get "common.yaml"
    && host.sops.secrets."cortendesk/server_public_key".key == "cortendesk/server_public_key"
    && !(host.sops.secrets ? "rustdesk/server_public_key")
    && !(host.sops.secrets ? "rustdesk/server_private_key")
    && !host.services.rustdesk-server.openFirewall
    &&
      host.systemd.services.${
        if name == "fra0" then "rustdesk-signal" else "rustdesk-relay"
      }.serviceConfig.StateDirectory == "rustdesk"
  )
  [
    "fra0"
    "cu"
  ];
assert lib.all
  (key: (builtins.getAttr key fra0.sops.secrets).sopsFile == fra0.sops-file.get "common.yaml")
  [
    "cortendesk/server_private_key"
    "cortendesk/app_key"
    "cortendesk/server_secret"
    "cortendesk/oidc_client_secret"
    "password"
  ];
assert
  (builtins.getAttr "cortendesk/server_private_key" fra0.sops.secrets).key
  == "cortendesk/server_private_key";
assert lib.elem
  "private-key:${(builtins.getAttr "cortendesk/server_private_key" fra0.sops.secrets).path}"
  signal.serviceConfig.LoadCredential;
assert lib.elem
  "public-key:${(builtins.getAttr "cortendesk/server_public_key" fra0.sops.secrets).path}"
  fra0.systemd.services."${backend}-cortendesk".serviceConfig.LoadCredential;
assert signal.environment.UDP_PUNCH == "N" && signal.environment.IPV6_PUNCH == "N";
assert signal.environment.ALWAYS_USE_RELAY == "Y";
assert !(signal.environment ? MUST_LOGIN) && !(signal.environment ? RUSTDESK_API_JWT_KEY);
assert lib.elem "cortendesk-bootstrap.service" signal.requires;
assert lib.elem "cortendesk-bootstrap.service" signal.after;
assert lib.elem "rustdesk-signal.service" fra0.systemd.services.cortendesk-bootstrap.wants;
assert fra0.services.rustdesk-server.signal.relayHosts == [ "cu.dora.im:50569" ];
assert container.environment.CORTENDESK_RELAY_SERVER == "cu.dora.im:50569";
assert container.environment.CORTENDESK_EMBEDDED_SERVER == "false";
assert container.environment.CORTENDESK_HTTP_PORT == "21114";
assert container.environment.CORTENDESK_WS_ID_URL == "wss://rustdesk.dora.im/ws/id";
assert container.environment.CORTENDESK_WS_RELAY_URL == "wss://cu.dora.im:50569/ws/relay";
assert container.environment.CORTENDESK_ADMIN_USER == "i";
assert container.environment.SESSION_DRIVER == "database";
assert container.environment.SESSION_SECURE_COOKIE == "true";
assert container.ports == [ ] && lib.elem "--network=host" container.extraOptions;
assert lib.hasInfix "@sha256:" container.image;
assert
  !lib.any (
    volume: lib.hasInfix "/var/lib/rustdesk" volume || lib.hasInfix "docker.sock" volume
  ) container.volumes;
assert lib.elem "${backend}-cortendesk.service" fra0.systemd.services.cortendesk-bootstrap.partOf;
assert container.environment.DB_CONNECTION == "sqlite";
assert container.environment.DB_DATABASE == "/data/database.sqlite";
assert !(container.environment ? DB_PASSWORD) && !(container.environment ? DB_SOCKET);
assert !(fra0.sops.secrets ? "cortendesk/db_secret");
assert !(lib.elem "cortendesk" fra0.services.mysql.ensureDatabases);
assert !(lib.elem "mysql.service" fra0.systemd.services."${backend}-cortendesk".requires);
assert !lib.any (volume: lib.hasInfix "/run/mysqld" volume) container.volumes;
assert !(lib.elem "rustdesk" fra0.services.postgresql.ensureDatabases);
assert cfg.oidc.adminEmail == null;
assert
  cfg.iceServers == [
    "stun:stun.chat.bilibili.com:3478"
    "stun:stun.miwifi.com:3478"
  ];
assert fra0.services.traefik.proxies.cortendesk-id.target == "http://127.0.0.1:21118";
assert cu.services.traefik.proxies.cortendesk-relay.target == "http://127.0.0.1:21119";
assert cu.services.traefik.proxies.cortendesk-relay.entryPoints == [ "https-alt" ];
assert fra0.services.traefik.proxies.cortendesk-id.entryPoints == [ "https" ];
assert lib.hasInfix "!Path(`/ws/relay`)" fra0.services.traefik.proxies.cortendesk.rule;
assert !fra0.services.traefik.staticConfigOptions.entryPoints.https.forwardedHeaders.insecure;
assert !fra0.services.traefik.staticConfigOptions.entryPoints.https.proxyProtocol.insecure;
assert !cu.services.traefik.staticConfigOptions.entryPoints.https-alt.forwardedHeaders.insecure;
assert !cu.services.traefik.staticConfigOptions.entryPoints.https-alt.proxyProtocol.insecure;
assert relay.environment.SINGLE_BANDWIDTH == "128" && relay.environment.LIMIT_SPEED == "128";
assert relay.environment.TOTAL_BANDWIDTH == "572.20458984375";
assert !(lib.hasInfix "redirect" cu.networking.nftables.tables.rustdesk-ports.content);
assert
  lib.intersectLists [
    cu.ports.rustdesk-relay
    cu.ports.rustdesk-relay-ws
  ] cu.networking.firewall.allowedTCPPorts == [ ];
assert
  lib.intersectLists [
    cu.ports.rustdesk-relay
    cu.ports.rustdesk-relay-ws
  ] cu.networking.firewall.allowedUDPPorts == [ ];
assert lib.intersectLists [ 21115 21116 21118 ] fra0.networking.firewall.allowedTCPPorts == [ ];
assert !(lib.elem 21116 fra0.networking.firewall.allowedUDPPorts);
assert cu.services.tailscalePeerRelay.port == 50565;
assert cu.services.dn42.natTPort == 50568;
assert !(configurations.sjc0.config.virtualisation.oci-containers.containers ? cortendesk);
pkgs.runCommand "cortendesk-cluster-test"
  {
    nativeBuildInputs = [
      python
      server
      pkgs.php
    ];
    CORTENDESK_SOURCE = source;
    CORTENDESK_IDENTITY_HELPER = "${legacy}/runtime.py";
  }
  ''
      python3 -B ${legacy}/test-runtime.py -v
      python3 -B ${./cortendesk-identity-test.py} -v
      python3 -B ${./cortendesk-oidc-test.py} ${source}/scripts/keycloak-client.py
      python3 -B ${./cortendesk-console-test.py} ${source}/scripts/console-runtime.py ${legacy}/runtime.py
      python3 -B ${./cortendesk-secrets-test.py} ${source}/scripts/generate-secrets.py
    php -l ${source}/scripts/bootstrap.php
    php -l ${./cortendesk-bootstrap-test.php}
      python3 -B ${./cortendesk-services-test.py} --hbbs ${server}/bin/hbbs --hbbr ${server}/bin/hbbr \
        --helpers ${legacy}/test-services.py
      touch "$out"
  ''
