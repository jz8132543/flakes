{
  lib,
  pkgs,
  ...
}:
let
  shellScriptMimeTypes = [
    "application/x-shellscript"
    "text/x-shellscript"
    "x-content/unix-software"
  ];
  shellScriptRunner = pkgs.writeShellApplication {
    name = "shell-script-runner";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      if [[ $# -ne 1 ]]; then
        printf 'Expected one shell script or media directory path\n' >&2
        exit 1
      fi
      script=$(realpath -e -- "$1")
      if [[ -d "$script" ]]; then
        cd -- "$script"
        # Follow the media autorun order; autorun.sh need not be executable.
        for entry in .autorun autorun; do
          if [[ -f "$entry" && -x "$entry" ]]; then
            exec "./$entry"
          fi
        done
        script="$script/autorun.sh"
      fi
      if [[ ! -f "$script" || ! -r "$script" ]]; then
        printf 'Not a readable script: %s\n' "$script" >&2
        exit 1
      fi
      cd -- "$(dirname -- "$script")"
      # SecU uses the host Qt5 runtime; keep file drags on native Wayland with GNOME/DDE.
      if [[ "$(basename -- "$script")" == autorun.sh &&
            -f ".Linux/$(uname -m)/SecU.out" &&
            "''${XDG_SESSION_TYPE:-}" == wayland &&
            -n "''${WAYLAND_DISPLAY:-}" ]]; then
        export QT_QPA_PLATFORM='wayland;xcb'
      fi
      exec ${lib.getExe pkgs.bash} -- "$script"
    '';
  };
  shellScriptAssociations = lib.genAttrs shellScriptMimeTypes (_: [ "shell-script-runner.desktop" ]);
in
{
  imports = [
    # ./storage-papers.nix (Migrated to NixOS system-level autofs)
    ../obsidian-livesync.nix
    # ./zotero.nix  # disabled due to Zotero build issues
    ../claude-code.nix
  ];

  home.packages = with pkgs; [
    shellScriptRunner
    telegram-desktop
    ffmpeg
    thunderbird
    kdePackages.okular
    # nur.repos.fym998.wpsoffice-cn-fcitx
    # nur.repos.xddxdd.baidupcs-go
    # nur.repos.xddxdd.wechat-uos
    nur.repos.xddxdd.qqmusic
    remmina
    element-desktop
    linux-wifi-hotspot
    distrobox
    man-pages
    man-pages-posix
    # APPS
    # logseq (obsidian and zotero managed in their respective dedicated modules)
    onlyoffice-desktopeditors
    typst
    tinymist
    wechat
    antigravity-ide-fhs
    nur.repos.MCSeekeri.workbuddy-macos
    # CD/DVD Burning is configured system-wide via programs.k3b.
    # kdePackages.k3b
    # vcdimager
    feishu
    cmcc-jtydn
  ];
  programs = {
    intelli-shell = {
      enable = true;
    };
    # Document viewer
    zathura = {
      enable = true;
      options = {
        selection-clipboard = "clipboard";
        scroll-page-aware = "true";
        scroll-full-overlap = "0.01";
        scroll-step = "100";
      };
    };
    thunderbird = {
      enable = true;
      profiles = {
        default = {
          isDefault = true;
          search = {
            force = true;
            default = "ddg";
            privateDefault = "ddg";
          };
        };
      };
    };
    yt-dlp = {
      enable = true;
      settings = {
        audio-format = "best";
        audio-quality = 0;
        embed-chapters = true;
        embed-metadata = true;
        embed-subs = true;
        embed-thumbnail = true;
        remux-video = "aac>m4a/mov>mp4/mkv";
        sponsorblock-mark = "sponsor";
        sub-langs = "all";
      };
    };
    tealdeer = {
      enable = true;
      settings = {
        display = {
          use_pager = true;
          compact = true;
        };
        updates = {
          auto_update = true;
          auto_update_interval_hours = 168;
        };
      };
    };
  };
  editorconfig = {
    enable = true;
    settings = {
      "*" = {
        charset = "utf-8";
        end_of_line = "lf";
        insert_final_newline = true;
        trim_trailing_whitespace = true;
        indent_style = "space";
      };
      "*.nix" = {
        indent_size = 2;
      };
      "*.lua" = {
        indent_size = 3;
      };
      "*.typ" = {
        indent_size = 2;
      };
      "*.c" = {
        indent_size = 2;
      };
      "{Makefile,makefile}" = {
        indent_style = "tab";
      };
    };
  };
  dconf.settings = {
    "org/virt-manager/virt-manager/connections" = {
      autoconnect = [ "qemu+ssh://tippy@shg0:22/system" ];
      uris = [
        "qemu+ssh://tippy@shg0:22/system"
        "qemu:///system"
      ];
    };
    "org/virt-manager/virt-manager/vmlist-fields" = {
      disk-usage = true;
      network-traffic = true;
    };
  };

  xdg.mimeApps = {
    enable = true;
    associations.added = shellScriptAssociations;
    defaultApplications = shellScriptAssociations;
  };

  xdg.configFile = lib.mkMerge [
    (lib.genAttrs [ "dde-mimeapps.list" ] (_: {
      text = lib.generators.toINI { } {
        "Default Applications" = lib.genAttrs shellScriptMimeTypes (_: "shell-script-runner.desktop");
      };
    }))
  ];

  xdg.desktopEntries = {
    shell-script-runner = {
      name = "Run Shell Script";
      comment = "Run a shell script or media startup program without opening a terminal";
      exec = "${lib.getExe shellScriptRunner} %f";
      mimeType = shellScriptMimeTypes;
      terminal = false;
      noDisplay = true;
    };
    antigravity-ide = {
      name = "Antigravity IDE";
      genericName = "Text Editor";
      exec = "antigravity-ide --password-store=kwallet6 --remote-debugging-port=9000 %F";
      icon = "antigravity-ide";
      terminal = false;
      categories = [
        "Development"
        "IDE"
        "TextEditor"
      ];
      startupNotify = true;
    };
  };

  # Keep Chrome-compatible executable variables for Playwright/browser integration.
  home.sessionVariables = {
    CHROME_BIN = lib.getExe pkgs.chromium;
    CHROME_PATH = lib.getExe pkgs.chromium;
  };
  home.global-persistence = {
    directories = [
      ".config/CMCC-JTYDN"
      ".config/rustdesk"
      ".local/share/cmcc-jtydn"
      ".local/share/TelegramDesktop"
      ".thunderbird"
      ".config/weixin"
      ".local/share/Kingsoft"
      ".config/Kingsoft"
      ".config/Element"
      ".logseq"
      ".config/Logseq"
      ".config/obsidian"
      ".local/share/obsidian"
      "Sync/.obsidian"
      "Sync/.livesync"
      "Zotero"
      ".zotero"
      ".local/share/keyrings"
      ".local/share/kwalletd"
      # google ai editor (antigravity)
      ".config/Antigravity"
      ".config/Antigravity IDE"
      ".antigravity"
      ".antigravity-ide"
      ".gemini"
      ".pki"
      ".antigravity-server"
      ".config/opencode"
      ".local/share/opencode"
      ".opencode"
      ".codex"
      ".local/share/connections"
      ".config/connections"
      ".cache/connections"
      ".local/share/remmina"
      ".config/remmina"
      ".config/onlyoffice"
      ".config/google-chrome"
      ".cache/google-chrome"
      ".config/Mumble"
      ".config/TeamSpeak"
      ".config/jellyfin-desktop"
      ".config/Cursor"
      ".cache/Cursor"
      ".local/share/okular"
      ".config/linux-wifi-hotspot"
      ".config/zathura"
      ".local/share/zathura"
      ".config/dconf"
      ".codex"
      ".config/Devin"
      ".devin"
      ".local/share/Devin"
      ".workbuddy"
      ".config/WorkBuddy"
      # WorkBuddy stores login credentials outside its main data directory.
      ".local/share/CodeBuddyExtension/Data/Public/auth"
    ];
    files = [
      # ".config/monitors.xml" # Removed to allow GNOME to adaptively configure monitors based on EDID
    ];
  };

  # home.activation.extractMs365Icons = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
  #       OFFICE_DIR="$HOME/.local/share/ms365/prefix/drive_c/Program Files/Microsoft Office/root/Office16"
  #       ICONS_DIR="$HOME/.local/share/icons/hicolor"
  #       if [ -d "$OFFICE_DIR" ] && [ ! -f "$ICONS_DIR/256x256/apps/ms365-word.png" ]; then
  #         tmp=$(${pkgs.coreutils}/bin/mktemp -d)
  #         for app in word excel powerpoint onenote outlook access publisher; do
  #           case "$app" in
  #             word) exe="WINWORD" ;; excel) exe="EXCEL" ;; powerpoint) exe="POWERPNT" ;;
  #             onenote) exe="ONENOTE" ;; outlook) exe="OUTLOOK" ;; access) exe="MSACCESS" ;; publisher) exe="MSPUB" ;;
  #           esac
  #           name="ms365-$app"
  #           group=$(${pkgs.icoutils}/bin/wrestool -l -t 14 "$OFFICE_DIR/$exe.EXE" 2>/dev/null | ${pkgs.coreutils}/bin/head -1 | ${pkgs.gnused}/bin/sed -n "s/.*--name=\([^ ]*\).*/\1/p")
  #           if [ -n "$group" ] && ${pkgs.icoutils}/bin/wrestool -x -t 14 -n "$group" -o "$tmp/$app.ico" "$OFFICE_DIR/$exe.EXE" 2>/dev/null; then
  #             ${pkgs.python3}/bin/python3 - "$tmp/$app.ico" "$ICONS_DIR" "$name" << "PY"
  #   import os, struct, sys
  #   ico, icons_dir, name = sys.argv[1:]
  #   data = open(ico, "rb").read()
  #   for i in range(struct.unpack_from("<H", data, 4)[0]):
  #       w, h, _, _, _, _, size, off = struct.unpack_from("<BBBBHHII", data, 6 + 16 * i)
  #       w, img = w or 256, data[off:off + size]
  #       if w in (16, 24, 32, 48, 64, 128, 256) and w == (h or 256) and img[:8] == b"\x89PNG\r\n\x1a\n":
  #           path = os.path.join(icons_dir, f"{w}x{w}", "apps", f"{name}.png")
  #           os.makedirs(os.path.dirname(path), exist_ok=True)
  #           open(path, "wb").write(img)
  #   PY
  #           fi
  #         done
  #         ${pkgs.coreutils}/bin/rm -rf "$tmp"
  #         ${pkgs.gtk3}/bin/gtk-update-icon-cache -q -t "$ICONS_DIR" 2>/dev/null || true
  #       fi
  # '';
}
