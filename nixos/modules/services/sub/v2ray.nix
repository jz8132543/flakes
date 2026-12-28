{ config, lib, ... }:
let
  cfg = config.services.subscriptionPublisher;
  generated = cfg._generated;
  v2rayUrisForNode =
    node:
    let
      server = generated.publicServer node.server;
      serverName = generated.nodeServerName node;
      safeName = lib.replaceStrings [ " " "#" "%" ] [ "-" "-" "-" ] node.name;
      xhttpExtra = cfg.xhttpExtra // {
        xPaddingObfsMode =
          if (node.xPaddingObfsMode or null) == null then
            cfg.xhttpExtra.xPaddingObfsMode
          else
            node.xPaddingObfsMode;
      };
      transportQuery =
        if cfg.transport == "xhttp" then
          "type=xhttp&path=${
            lib.escapeURL (node.xhttpPath or cfg.xhttpPath)
          }&host=${lib.escapeURL serverName}&mode=${cfg.xhttpMode}&extra=${lib.escapeURL (builtins.toJSON xhttpExtra)}"
        else
          "type=tcp&flow=xtls-rprx-vision";
      realityUri = "vless://${
        config.sops.placeholder."xray/uuid"
      }@${server}:${toString node.port}?encryption=none&security=reality&sni=${lib.escapeURL serverName}&fp=chrome&${transportQuery}&pbk=${
        config.sops.placeholder."xray/public_key"
      }&sid=${config.sops.placeholder."xray/short_id"}#${lib.escapeURL "${safeName}-TCP"}";
    in
    [ realityUri ];
  content = lib.concatStringsSep "\n" (
    lib.concatMap v2rayUrisForNode (lib.filter (node: node.type == "vless") cfg.nodes)
  );
in
{
  config = lib.mkIf cfg.enable {
    sops.templates."subscription/v2ray.txt" = {
      owner = "nginx";
      mode = "0400";
      inherit content;
    };
  };
}
