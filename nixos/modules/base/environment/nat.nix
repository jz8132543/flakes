{ config, lib, ... }:
let
  cfg = config.environment;
in
{
  options.environment = {
    isNAT = lib.mkEnableOption "NAT mode";
    altHTTPS = lib.mkOption {
      type = lib.types.int;
      default = 8443;
      description = "Alternative HTTPS port.";
    };
    altHTTP = lib.mkOption {
      type = lib.types.int;
      default = 8080;
      description = "Alternative HTTP port.";
    };
  };

  config.services.traefik.staticConfigOptions.entryPoints = lib.optionalAttrs cfg.isNAT {
    https-alt = {
      address = lib.mkForce ":${toString cfg.altHTTPS}";
      inherit (config.services.traefik.staticConfigOptions.entryPoints.https)
        forwardedHeaders
        proxyProtocol
        transport
        http
        ;
    };
  };
}
