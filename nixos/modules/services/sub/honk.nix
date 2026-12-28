{ config, lib, ... }:
let
  cfg = config.services.subscriptionPublisher;
  generated = cfg._generated;
  content = lib.concatStringsSep "\n" (
    map (
      node:
      let
        server = generated.publicServer node.server;
        serverName = generated.nodeServerName node;
        safeName = lib.replaceStrings [ " " "#" "%" ] [ "-" "-" "-" ] node.name;
        honkExtra = {
          xPaddingBytes = cfg.xhttpExtra.xPaddingBytes;
          scMaxEachPostBytes = cfg.xhttpScMaxEachPostBytes;
          scMinPostsIntervalMs = cfg.xhttpScMinPostsIntervalMs;
        };
        transportQuery =
          if cfg.transport == "xhttp" then
            "type=xhttp&path=${lib.escapeURL cfg.xhttpPath}&host=${lib.escapeURL serverName}&mode=${cfg.xhttpMode}&extra=${lib.escapeURL (builtins.toJSON honkExtra)}"
          else
            "type=tcp&flow=xtls-rprx-vision";
      in
      "vless://${
        config.sops.placeholder."xray/uuid"
      }@${server}:${toString node.port}?encryption=none&security=reality&sni=${lib.escapeURL serverName}&fp=chrome&${transportQuery}&pbk=${
        config.sops.placeholder."xray/public_key"
      }&sid=${config.sops.placeholder."xray/short_id"}#${safeName}"
    ) (lib.filter (node: node.type == "vless" && node.clientTransport == "tcp") generated.expandedNodes)
  );
in
{
  config = lib.mkIf cfg.enable {
    sops.templates."subscription/honk.txt" = {
      owner = "nginx";
      mode = "0400";
      inherit content;
    };
  };
}
