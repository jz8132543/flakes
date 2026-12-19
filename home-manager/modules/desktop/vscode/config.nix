{
  config,
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  catalogPath = "${config.home.homeDirectory}/.local/state/kilo/magpie-models.json";
  catalogDirectory = builtins.dirOf catalogPath;
  catalogPluginPath = "${config.home.homeDirectory}/.config/kilo/plugins/model-catalog.js";
  starCodexPluginPath = "${config.home.homeDirectory}/.config/kilo/plugins/star-codex.js";
  catalogPlugin = pkgs.writeText "kilo-magpie-model-catalog.js" (
    builtins.replaceStrings [ "@KILO_MODEL_CATALOG@" ] [ catalogPath ] (
      builtins.readFile ./model-catalog.js
    )
  );
  starCodexPlugin = pkgs.writeText "kilo-star-codex.js" (builtins.readFile ./star-codex.js);
  modelFetcher = pkgs.writeText "kilo-fetch-magpie-models.py" (builtins.readFile ./fetch-models.py);
  configMerger = pkgs.writeText "kilo-merge-config.py" (builtins.readFile ./merge-config.py);
  kiloConfig = {
    "$schema" = "https://app.kilo.ai/config.json";
    disabled_providers = [ ];
    permission = "allow";
    plugin = [
      "file://${catalogPluginPath}"
      "file://${starCodexPluginPath}"
    ];
    provider.api = {
      name = "API";
      npm = "@ai-sdk/openai-compatible";
      options.baseURL = "https://api.dora.im/v1";
      models = { };
    };
  };
  managedKiloConfig = pkgs.writeText "kilo-managed-config.json" (builtins.toJSON kiloConfig);
in
{
  programs.vscode = {
    enable = true;
    # Chromium does not recognize Umbriel; keep credentials in GNOME Keyring.
    package = pkgs.vscode.override {
      # Electron exports the X11 window's menu to the Plasma AppMenu registrar.
      # commandLineArgs = "--password-store=gnome-libsecret" + lib.optionalString plasma " --ozone-platform=x11";
      commandLineArgs = "--password-store=gnome-libsecret";
    };
    profiles.default.extensions = with pkgs.vscode-extensions; [
      # TODO nix flake show broken due to IFD
      # ms-vscode.cpptools
    ];
    profiles.default.userSettings = {
      "window.menuBarVisibility" = "visible";
      "window.titleBarStyle" = "custom";
    };
    profiles.default.enableUpdateCheck = false;
    profiles.default.enableExtensionUpdateCheck = false;
  };

  home.activation.patchVSCodeServer = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    mkdir -p "$HOME/.vscode-server"
    ${pkgs.findutils}/bin/find "$HOME/.vscode-server" -maxdepth 3 -name node -exec $DRY_RUN_CMD ln -sf $VERBOSE_ARG ${pkgs.nodejs}/bin/node {} \;
  '';

  home.global-persistence.directories = [
    ".vscode"
    ".vscode-server"
    ".config/Code"
    ".vscode-shared"
    ".config/kilo"
    ".local/share/kilo"
    ".local/state/kilo"
  ];

  home.file.".config/kilo/plugins/model-catalog.js".source = catalogPlugin;
  home.file.".config/kilo/plugins/star-codex.js".source = starCodexPlugin;

  home.activation.syncKiloConfig = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
    $DRY_RUN_CMD ${pkgs.python3}/bin/python ${configMerger} ${lib.escapeShellArg "${config.home.homeDirectory}/.config/kilo/kilo.jsonc"} ${managedKiloConfig}
  '';

  systemd.user.services.kilo-model-catalog = lib.mkIf (osConfig ? sops) {
    Unit.Description = "Refresh Kilo models from Magpie";
    Service = {
      Type = "oneshot";
      LoadCredential = [ "api-key:${config.sops.secrets.openai_api_key.path}" ];
      Environment = [
        "MAGPIE_MODELS_URL=https://api.dora.im/v1/models"
        "KILO_MODEL_CATALOG=${catalogPath}"
      ];
      UMask = "0077";
      NoNewPrivileges = true;
      PrivateTmp = true;
      ExecStart = "${pkgs.python3}/bin/python ${modelFetcher}";
    };
    Install.WantedBy = [ "default.target" ];
  };

  systemd.user.timers.kilo-model-catalog = lib.mkIf (osConfig ? sops) {
    Unit.Description = "Periodically refresh the Kilo Magpie model catalog";
    Timer = {
      OnStartupSec = "1min";
      OnUnitActiveSec = "12h";
      Unit = "kilo-model-catalog.service";
    };
    Install.WantedBy = [ "timers.target" ];
  };

  home.activation.prepareKiloModelCatalog = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    $DRY_RUN_CMD install -d -m 700 ${lib.escapeShellArg catalogDirectory}
  '';

  sops.secrets.openai_api_key = lib.mkIf (osConfig ? sops) { };
}
