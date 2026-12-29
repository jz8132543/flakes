{ lib, ... }:
{
  options.services.cdn-haproxy = {
    enable = lib.mkEnableOption "the dedicated CDN HAProxy data plane";
    control = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Whether this host owns the CDN authoritative DNS control plane.";
    };
  };
}
