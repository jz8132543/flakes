{
  inputs,
  ...
}:
let
  mkExtensionSettings = builtins.mapAttrs (
    _: slug: {
      install_url = "https://addons.mozilla.org/firefox/downloads/latest/${slug}/latest.xpi";
      installation_mode = "force_installed";
    }
  );
in
{
  imports = [ inputs.zen-browser.homeModules.twilight ];

  programs.zen-browser = {
    enable = true;
    enablePrivateDesktopEntry = true;

    policies = {
      DisableAppUpdate = true;
      DisableTelemetry = true;
      DisablePocket = true;
      DontCheckDefaultBrowser = true;
      PasswordManagerEnabled = false;
      ExtensionSettings = mkExtensionSettings {
        # Keep credentials in Bitwarden instead of Zen's built-in credential manager.
        "{446900e4-71c2-419f-a6a7-df9c091e268b}" = builtins.concatStringsSep "" [
          "bitwarden-pass"
          "word-manager"
        ];
        # Block trackers and advertisements in every profile.
        "uBlock0@raymondhill.net" = "ublock-origin";
        # Save papers and metadata directly from the browser.
        "zotero@chnm.gmu.edu" = "zotero-connector";
      };
      # Seed uBlock's built-in lists while leaving its dashboard available for
      # further user customization.
      "3rdparty".Extensions."uBlock0@raymondhill.net".toOverwrite = {
        filterLists = [
          "user-filters"
          "ublock-filters"
          "ublock-badware"
          "ublock-privacy"
          "ublock-unbreak"
          "easylist"
          "easyprivacy"
          "adguard-spyware-url"
        ];
      };
    };

    profiles.default = {
      # Betterfox supplies privacy, telemetry, and performance defaults. These
      # profile settings intentionally override only the usability trade-offs.
      presets.betterfox.enable = true;
      presets.catppuccin = {
        enable = true;
        flavor = "Mocha";
        accent = "Mauve";
      };

      search = {
        force = true;
        default = "ddg";
        privateDefault = "ddg";
      };

      settings = {
        "zen.welcome-screen.seen" = true;
        "zen.workspaces.continue-where-left-off" = true;
        "zen.view.compact.hide-tabbar" = true;
        "zen.urlbar.behavior" = "float";
        "zen.tabs.vertical" = true;
        "zen.tabs.show-new-tab-button-top" = true;
        "zen.theme.content-element-separation" = true;
        "zen.theme.hide-unified-extensions-button" = false;

        "browser.newtabpage.activity-stream.feeds.topsites" = false;
        "browser.newtabpage.activity-stream.showSponsoredTopSites" = false;
        "browser.urlbar.suggest.searches" = true;
        "browser.urlbar.trimURLs" = false;
        "browser.tabs.closeWindowWithLastTab" = false;
        "browser.tabs.warnOnClose" = false;
        "browser.download.useDownloadDir" = false;
        "browser.download.alwaysOpenPanel" = false;
        "browser.aboutConfig.showWarning" = false;

        "privacy.trackingprotection.enabled" = true;
        "privacy.trackingprotection.socialtracking.enabled" = true;
        "privacy.userContext.enabled" = true;
        "network.cookie.cookieBehavior" = 5;

        # Preserve GPU compositing and hardware video decode on Wayland.
        "gfx.webrender.all" = true;
        "media.ffmpeg.vaapi.enabled" = true;
        "media.hardware-video-decoding.enabled" = true;
        "widget.dmabuf.force-enabled" = true;
      };
    };
  };

  home.global-persistence.directories = [
    ".config/zen"
    ".cache/zen"
  ];
}
