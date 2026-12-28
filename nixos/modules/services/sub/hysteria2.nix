{ config, lib, ... }:
{
  config.services.subscriptionPublisher._protocols.hysteria2 =
    {
      node,
      server,
      serverName,
      addressFamily,
    }:
    {
      inherit (node) name port;
      inherit server;
      type = "hysteria2";
      password = config.sops.placeholder."proxy/passwd";
      sni = serverName;
    }
    // lib.optionalAttrs (addressFamily != null) {
      "ip-version" = addressFamily;
    };
}
