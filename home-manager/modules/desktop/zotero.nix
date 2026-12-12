{
  config,
  inputs,
  lib,
  pkgs,
  osConfig,
  ...
}:
let
  profileDir = ".zotero/zotero/default";
  domain = osConfig.networking.domain;
  # 统一收拢到 ~/Storage 下：本地真实 SSD 目录，存放 SQLite 核心数据库
  zoteroDataDir = "${config.home.homeDirectory}/Storage/zotero";

in
{
  sops.secrets = {
    "koofr/email" = { };
    "koofr/password" = { };
    "openai_api_key" = { };
  };

  # Track upstream beta packaging; update with `nix flake update zotero-pkg`.
  home.packages = [
    inputs.zotero-pkg.packages.${pkgs.stdenv.hostPlatform.system}.zotero-beta
  ];

  home.global-persistence.directories = [
    ".zotero"
    "Storage/zotero"
  ];

  # 1. Zotero Profile 指向默认 profile
  home.file.".zotero/zotero/profiles.ini".text = ''
    [General]
    StartWithLastProfile=1
    Version=2

    [Profile0]
    Name=default
    IsRelative=1
    Path=default
    Default=1
  '';

  # Preferences contain the GPT API key; WebDAV credentials use Zotero's keystore.
  sops.templates."zotero-user-prefs" = {
    content = ''
      // ── 界面语言：纯正简体中文 ──
      user_pref("intl.locale.requested", "zh-CN");
      user_pref("extensions.zotero.locale", "zh-CN");
      user_pref("general.useragent.locale", "zh-CN");

      // ── 彻底关闭 Zotero 首次启动新手向导、快速设置、导览与所有弹窗 ──
      user_pref("extensions.zotero.firstRun", false);
      user_pref("extensions.zotero.firstRunGuidance", false);
      user_pref("extensions.zotero.firstRun.showTour", false);
      user_pref("extensions.zotero.tour.completed", true);
      user_pref("extensions.zotero.whatsNew.showOnUpdate", false);
      user_pref("browser.rights.3.shown", true);
      user_pref("browser.tabs.warnOnClose", false);
      user_pref("toolkit.telemetry.prompted", 2);
      user_pref("toolkit.telemetry.rejected", true);

      // ── 数据目录指向 ~/Storage/zotero（本地 SSD 目录，支持毫秒级全文检索）──
      user_pref("extensions.zotero.useDataDir", true);
      user_pref("extensions.zotero.dataDir", "${zoteroDataDir}");

      // Do not configure linked attachments against a FUSE mount. Existing linked
      // attachments remain application-owned and require explicit migration.

      // ── 核心端点重定向：直连自建 Altero 数据同步服务（末尾斜杠严格保留）──
      user_pref("extensions.zotero.api.url", "https://zotero.${domain}/");
      user_pref("extensions.zotero.streaming.url", "wss://zotero.${domain}/stream");

      // Stored personal-library attachments use Koofr directly, independently of FUSE.
      // Existing linked attachments remain linked and are not migrated automatically.
      user_pref("extensions.zotero.sync.storage.enabled", true);
      user_pref("extensions.zotero.sync.storage.protocol", "webdav");
      user_pref("extensions.zotero.sync.storage.scheme", "https");
      user_pref("extensions.zotero.sync.storage.url", "app.koofr.net/dav/Koofr");
      user_pref("extensions.zotero.sync.storage.downloadMode.personal", "on-demand");
      user_pref("extensions.zotero.sync.auto", true);

      // ── 插件自动化配置（免弹窗信任与自启动）──
      user_pref("extensions.autoDisableScopes", 0);
      user_pref("extensions.enabledScopes", 15);
      user_pref("extensions.update.enabled", true);
      user_pref("extensions.update.autoUpdateDefault", true);

      // ── Better BibTeX 自动化首选项 ──
      user_pref("extensions.zotero.translators.better-bibtex.citekeyFormat", "[auth:lower][year][veryshorttitle:lower]");
      user_pref("extensions.zotero.translators.better-bibtex.autoPinDelay", 2);
      user_pref("extensions.zotero.translators.better-bibtex.exportBibTeXStrings", "detect");

      // ── Zotero GPT 官方原生字段：完整自动写入公网 URL、API Key 与默认模型 ──
      user_pref("extensions.zotero.zoterogpt.api", "https://cpa.${domain}/v1/chat/completions");
      user_pref("extensions.zotero.zoterogpt.secretKey", "${config.sops.placeholder."openai_api_key"}");
      user_pref("extensions.zotero.zoterogpt.model", "gpt-4o");
      user_pref("extensions.zotero.zoterogpt.api.protocol", "openai-chat");
      user_pref("extensions.zotero.zoterogpt.prompt.system", "You are a large language model serving Zotero plugin called Awesome GPT. You can directly output markdown language. Output language is Simplified Chinese.");
    '';
    path = "${config.home.homeDirectory}/${profileDir}/user.js";
  };

  # Run this once in Zotero's Tools > Developer > Run JavaScript (async).
  # No password preference/CLI exists upstream. Let Zotero own its OS keystore;
  # never overwrite logins.json/key4.db or put credentials in generated JS.
  xdg.dataFile."zotero/koofr-credentials.js".text = ''
    if (Zotero.Sync.Runner.syncInProgress) {
      throw new Error("Wait for synchronization to finish before importing credentials.");
    }
    const wasAutomatic = Zotero.Prefs.get("sync.auto");
    Zotero.Prefs.set("sync.auto", false);
    try {
      const username = (await Zotero.File.getContentsAsync(${
        builtins.toJSON config.sops.secrets."koofr/email".path
      })).replace(/[\r\n]+$/, "");
      const password = (await Zotero.File.getContentsAsync(${
        builtins.toJSON config.sops.secrets."koofr/password".path
      })).replace(/[\r\n]+$/, "");
      if (!username || !password || /[\r\n\0]/.test(username + password)) {
        throw new Error("Missing or invalid Koofr credentials.");
      }
      Zotero.Prefs.set("sync.storage.username", username);
      const controller = Zotero.Sync.Runner.getStorageController("webdav");
      controller.clearCachedCredentials();
      await controller.setPassword(password);
      controller.verified = false;
      return "Credentials imported. Reopen Sync settings and verify the server.";
    } finally {
      Zotero.Prefs.set("sync.auto", wasAutomatic);
    }
  '';

  home.activation.initZoteroProfile = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    ${pkgs.coreutils}/bin/mkdir -p "$HOME/${profileDir}/extensions"
    ${pkgs.coreutils}/bin/mkdir -p "${zoteroDataDir}"
  '';

  # Seed writable plugins only when absent, after HM removes its old store links.
  # Zotero owns subsequent updates; rebuilds must not downgrade updated plugins.
  home.activation.seedZoteroPlugins = lib.hm.dag.entryAfter [ "linkGeneration" ] (
    lib.concatMapStringsSep "\n"
      (plugin: ''
        target=${lib.escapeShellArg "${config.home.homeDirectory}/${profileDir}/extensions/${plugin.id}.xpi"}
        if [ ! -e "$target" ] && [ ! -L "$target" ]; then
          run ${pkgs.coreutils}/bin/install -m 0600 ${lib.escapeShellArg plugin.source} "$target"
        fi
      '')
      [
        {
          id = "better-bibtex@iris-advies.com";
          source = "${pkgs.zoteroPlugins.better-bibtex}/zotero-better-bibtex.xpi";
        }
        {
          id = "zoterogpt@polygon.org";
          source = "${pkgs.zoteroPlugins.zotero-gpt}/zotero-gpt.xpi";
        }
      ]
  );
}
