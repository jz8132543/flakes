{
  lib,
  pkgs,
  ...
}:
{
  options.services.cortendesk = {
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ../../../../pkgs/cortendesk-server { };
      description = "CortenDesk server release matched to the console image.";
    };
    domain = lib.mkOption {
      type = lib.types.strMatching "[A-Za-z0-9.-]+";
      default = "rustdesk.dora.im";
    };
    relayHost = lib.mkOption {
      type = lib.types.strMatching "[A-Za-z0-9.-]+";
      default = "cu.dora.im";
    };
    relayHttpsPort = lib.mkOption {
      type = lib.types.port;
      default = 50569;
      description = "cu's provider-mapped Traefik HTTPS port advertised to the browser client.";
    };
    iceServers = lib.mkOption {
      type = lib.types.nonEmptyListOf (lib.types.strMatching "stun:[A-Za-z0-9.-]+:[0-9]+");
      default = [
        "stun:stun.chat.bilibili.com:3478"
        "stun:stun.miwifi.com:3478"
      ];
      description = "Explicit STUN replacement list; TURN requires separate allocation acceptance.";
    };
    oidc = {
      issuer = lib.mkOption {
        type = lib.types.str;
        default = "https://sso.dora.im/realms/users";
      };
      clientId = lib.mkOption {
        type = lib.types.str;
        default = "cortendesk";
      };
      adminEmail = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Verified Keycloak email for initial account linking; null leaves manual verification outstanding.";
      };
    };
  };
}
