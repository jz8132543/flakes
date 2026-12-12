{
  config,
  pkgs,
  nixosModules,
  ...
}:
{
  imports = [
    nixosModules.services.aria2
    nixosModules.services.podman
    nixosModules.services.easytier-web
    # nixosModules.services.ntopng
  ];
  programs.k3b.enable = true;
  services.udev.extraRules = ''
    SUBSYSTEM=="block", KERNEL=="sr[0-9]*", GROUP="cdrom", MODE="0660"
  '';
  services.gvfs.enable = true;
  environment.systemPackages = with pkgs; [
    libmtp
    brasero # Added GNOME native burning tool
    qrcp
    android-tools
    wpsoffice-cn
    dvdplusrwtools
    peazip
    rustdesk
    # mihomo-party
  ];
  environment.shellAliases = {
    qrcp = "qrcp --port ${toString config.ports.qrcp}";
  };
  services.udev.packages = [ pkgs.libmtp ];
  networking.firewall.allowedTCPPorts = [
    config.ports.qrcp
  ];

  services.todesk.enable = true;
  programs.chromium = {
    enable = true;
    extensions = [
      # CookieCloud - 同步PT站点Cookie
      "ffjiejobkoibkjlhjnlgmcnnigeelbdl"
      # Bitwarden
      "nngceckbapebfimnlniiiahkandclblb"
      # uBlock Origin
      "cjpalhdlnbpafiamejdnhcphjbkeiagm"
      # PT-Depiler - PT站点效率工具
      "gfkgnjfipffpfdnfmcpaoajkidapcplc"
      # FluxDown owns browser download interception.
      "meleenglfggcmcajknpeeeiobnpfmahc"
      # Linkwarden - Bookmark Manager
      "efpglpohdfnodejoimcladancmgeibao"
      # Auto Tab Discard - 智能休眠标签页
      "jhnleheckmknfcgijgkadoemagpecfol"
    ];
    extraOpts = {
      ExtensionSettings."mpkodccbngfoacfalldjimigihfbocjn".installation_mode = "blocked";
      "3rdparty" = {
        "extensions" = {
          "ffjiejobkoibkjlhjnlgmcnnigeelbdl" = {
            "host" = "https://cookiecloud.${config.networking.domain or "dora.im"}";
          };
          "efpglpohdfnodejoimcladancmgeibao" = {
            "host" = "https://link.${config.networking.domain or "dora.im"}";
          };
        };
      };
    };
  };
}
