{ lib, ... }:
{
  options.services.cdn-haproxy = {
    enable = lib.mkEnableOption "the dedicated CDN HAProxy data plane";
    control = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Whether this host owns the CDN etcd and authoritative DNS control plane.";
    };
    trustedProxies = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Public edge CIDRs allowed to send PROXY protocol to the origin.";
    };
  };
}
