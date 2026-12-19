{ config, ... }:
let
  domain = config.networking.domain or "dora.im";
  forceInstall = url: {
    installation_mode = "force_installed";
    install_url = url;
  };
  mozillaAddon =
    slug: forceInstall "https://addons.mozilla.org/firefox/downloads/latest/${slug}/latest.xpi";
in
{
  programs.firefox = {
    enable = true;
    policies = {
      PasswordManagerEnabled = false;
      DisableFirefoxAccounts = true;
      DisablePocket = true;
      EnableTrackingProtection = {
        Value = true;
        Locked = true;
        Cryptomining = true;
        Fingerprinting = true;
      };
      Preferences = {
        "browser.newtabpage.activity-stream.feeds.topsites" = false;
        "browser.newtabpage.activity-stream.showSponsoredTopSites" = false;
        "browser.urlbar.autoFill.adaptiveHistory.enabled" = true;
        "browser.tabs.closeWindowWithLastTab" = false;
        # "media.peerconnection.enabled" = false;
        # Keep WebRender's compositor enabled for GPU-composited animations.
        "gfx.webrender.compositor" = true;
      };
      ExtensionSettings = {
        "{446900e4-71c2-419f-a6a7-df9c091e268b}" = mozillaAddon "bitwarden-password-manager";
        "suziwen1@gmail.com" =
          forceInstall "https://addons.mozilla.org/firefox/downloads/file/5017630/zeroomega-3.5.2.xpi";
        "uBlock0@raymondhill.net" = mozillaAddon "ublock-origin";
        "{4614e090-d5c4-4961-9eb4-5dd9f47d7d00}" = mozillaAddon "pt-depiler";
        "cookiecloud@kaiyuedrill.com" = mozillaAddon "cookiecloud2";
        "{83995834-31b3-4f96-b0cb-1e6790b39691}" = mozillaAddon "linkwarden";
        "{5efceaa7-f3a2-4e59-a54b-85319448e305}" = mozillaAddon "immersive-translate";
        "zotero@chnm.gmu.edu" = forceInstall "https://www.zotero.org/download/connector/dl?browser=firefox";
      };
      "3rdparty".Extensions = {
        "cookiecloud@kaiyuedrill.com".host = "https://cookiecloud.${domain}";
        "{83995834-31b3-4f96-b0cb-1e6790b39691}".host = "https://link.${domain}";
      };
    };
  };
  home.global-persistence.directories = [ ".mozilla" ];
}
