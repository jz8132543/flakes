{
  imports = [
    ./common.nix
    ./hysteria2.nix
    ./shadowsocks.nix
    ./tsubasa.nix
    ./vless.nix
    ./mihomo.nix
    ./mihomo-smart.nix
    ./aster.nix
    ./meow.nix
    ./v2ray.nix
    ./honk.nix
  ];

  services.subscriptionPublisher._enabledOutputs = [
    "mihomo"
    "mihomo-smart"
    "aster"
    "meow"
    "v2ray"
    "honk"
  ];
}
