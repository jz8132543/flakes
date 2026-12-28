{ config, lib, ... }:
{
  config.services.subscriptionPublisher._protocols.tsubasa =
    {
      node,
      server,
      addressFamily,
      ...
    }:
    {
      inherit (node) name port;
      inherit server;
      type = "tsubasa";
      password = config.sops.placeholder."proxy/passwd";
      udp = true;
      paths = 1;
      mtu = 1452;
      fec = true;
      obfs = false;
    }
    // lib.optionalAttrs (addressFamily != null) {
      "ip-version" = addressFamily;
    };
}
