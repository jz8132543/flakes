{ config, lib, ... }:
{
  config.services.subscriptionPublisher._protocols.vless =
    {
      node,
      server,
      serverName,
      addressFamily,
    }:
    let
      cfg = config.services.subscriptionPublisher;
      xhttpOptions = {
        path = node.xhttpPath or cfg.xhttpPath;
        host = serverName;
        mode = cfg.xhttpMode;
        x-padding-bytes = cfg.xhttpExtra.xPaddingBytes;
        x-padding-obfs-mode =
          if node.xPaddingObfsMode == null then cfg.xhttpExtra.xPaddingObfsMode else node.xPaddingObfsMode;
        x-padding-placement = cfg.xhttpExtra.xPaddingPlacement;
        x-padding-header = cfg.xhttpExtra.xPaddingHeader;
        x-padding-method = cfg.xhttpExtra.xPaddingMethod;
        reuse-settings = {
          max-connections = cfg.xhttpXmux.maxConnections;
          h-max-request-times = cfg.xhttpXmux.hMaxRequestTimes;
          h-max-reusable-secs = cfg.xhttpXmux.hMaxReusableSecs;
          h-keep-alive-period = cfg.xhttpXmux.hKeepAlivePeriod;
        };
        uplink-chunk-size = cfg.xhttpUplinkChunkSize;
        sc-max-each-post-bytes = cfg.xhttpScMaxEachPostBytes;
        sc-min-posts-interval-ms = cfg.xhttpScMinPostsIntervalMs;
      };
      vless = {
        inherit (node) name port;
        type = "vless";
        inherit server;
        uuid = config.sops.placeholder."xray/uuid";
        network = cfg.transport;
        tls = true;
        udp = false;
        servername = serverName;
        reality-opts = {
          public-key = config.sops.placeholder."xray/public_key";
          short-id = config.sops.placeholder."xray/short_id";
          support-x25519mlkem768 = true;
        };
        client-fingerprint = "chrome";
      }
      // lib.optionalAttrs (cfg.transport == "tcp") {
        flow = "xtls-rprx-vision";
      }
      // lib.optionalAttrs (cfg.transport == "xhttp") {
        xhttp-opts = xhttpOptions;
      };
    in
    vless
    // lib.optionalAttrs (addressFamily != null) {
      "ip-version" = addressFamily;
    };
}
