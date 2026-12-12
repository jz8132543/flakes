{
  lib,
  pkgs,
  ...
}:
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
  ];
}
