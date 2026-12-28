{ config, lib, ... }:
{
  config.services.subscriptionPublisher._protocols.ss =
    {
      node,
      server,
      addressFamily,
    }:
    {
      inherit (node) name port;
      inherit server;
      type = "ss";
      cipher = node.cipher or "2022-blake3-aes-128-gcm";
      password = if node.password != null then node.password else config.sops.placeholder."xray/uuid";
      udp = true;
    }
    // lib.optionalAttrs (addressFamily != null) {
      "ip-version" = addressFamily;
    };
}
