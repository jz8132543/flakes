{ lib, ... }:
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

}
