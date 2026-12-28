{
  config,
  inputs,
  lib,
  nixosModules,
  pkgs,
  ...
}:
let
  bitwig = pkgs.bitwig-studio.override { applyJarPatch = true; };
  # Apply uaccess before systemd's 73-seat-late.rules for the E2x2 WebHID interface.
  toppingUdevRules = pkgs.writeTextFile {
    name = "topping-e2x2-udev-rules";
    destination = "/etc/udev/rules.d/60-topping-e2x2.rules";
    text = ''
      KERNEL=="hidraw*", ATTRS{idVendor}=="152a", ATTRS{idProduct}=="8752", TAG+="uaccess"
    '';
  };
  grubFontSize = builtins.div (18 * config.environment.desktop.dpi + 48) 96;
  grubFont =
    pkgs.runCommand "grub-font-${toString grubFontSize}"
      {
        nativeBuildInputs = [ pkgs.grub2 ];
      }
      ''
        mkdir -p "$out"
        grub-mkfont \
          --size=${toString grubFontSize} \
          --name="DejaVu Sans" \
          ${pkgs.dejavu_fonts.minimal}/share/fonts/truetype/DejaVuSans.ttf \
          -o "$out/dejavu-sans-${toString grubFontSize}.pf2"
      '';
in
{
  imports =
    nixosModules.cloud.all
    ++ nixosModules.users.tippy.all
    ++ nixosModules.desktop.all
    ++ nixosModules.services.networking.dn42.all
    ++ [
      ./hardware-configuration.nix
      nixosModules.optimize.network-desktop
      nixosModules.services.haproxy
      nixosModules.optimize.dev
      nixosModules.services.ziwei-doushu
      inputs.macos-kvm-nix.nixosModules.default
    ]
    ++ nixosModules.services."ai-local".all;

  # 添加 Proxmark3 的 udev 规则（防止 ModemManager 占用并赋予 uaccess 权限）
  services.udev.extraRules = ''
    # Proxmark3 (RRG / Iceman & Legacy)
    SUBSYSTEM=="tty", ATTRS{idVendor}=="9ac4", ATTRS{idProduct}=="4b8f", MODE="0660", GROUP="dialout", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
    SUBSYSTEM=="tty", ATTRS{idVendor}=="2d2d", ATTRS{idProduct}=="504d", MODE="0660", GROUP="dialout", TAG+="uaccess", ENV{ID_MM_DEVICE_IGNORE}="1"
  '';
  services.udev.packages = [ toppingUdevRules ];

  services.duet.enable = true;
  programs.dde-file-manager.enable = false;
  programs.solaar.enable = lib.mkForce false;
  hardware.logitech.wireless.enable = lib.mkForce false;
  macos-kvm = {
    enable = true;
    autostart = false;
    user = "tippy";
    accountName = "tippy";
    accountPasswordFile = config.sops.secrets."password".path;
    primeOffload = true;
  };

  # Keep the tray's Start action available without starting the VM at login.
  systemd.user.services.macos-kvm = {
    description = "macOS Tahoe guest (on demand)";
    after = [ "graphical-session.target" ];
    partOf = [ "graphical-session.target" ];
    serviceConfig = {
      Type = "simple";
      TimeoutStartSec = "infinity";
      ExecStart = "${config.system.path}/bin/macos-kvm ensure";
      ExecStop = "${config.system.path}/bin/macos-kvm stop tahoe --timeout 90";
    };
  };

  sops.secrets."password" = {
    sopsFile = config.sops-file.get "common.yaml";
    owner = "tippy";
    mode = "0400";
  };

  services.tailscalePeerRelay.relayPorts = [ config.ports.tailscale-peer-relay-cu ];
  services.local-llm.workbench.enable = true;
  services.paseo.enable = true;

  services.local-llm.settings.strata = {
    enable = false;
    family = "qwen";
    model = "IQ3_XXS";
    context = "32768";
    parallel = 1;
    vision = "no";
    source = "huggingface";
    lowRam = "mmap";
    downloadProxy = "http://127.0.0.1:7890";
    port = config.ports.strata;
    dataDir = "/mnt/games/AI/strata";
  };

  services.local-llm.settings.strataUltra = {
    enable = true;
    dataDir = "/mnt/games/AI/strata-ultra";
    context = 8192;
    proxy = "http://127.0.0.1:7890";
  };

  environment.desktop.dpi = 144;
  boot.loader.grub.font = "${grubFont}/dejavu-sans-${toString grubFontSize}.pf2";
  boot.loader.grub2-theme = {
    enable = true;
    theme = "vimix";
    screen = "2k";
    customResolution = "2560x1600";
    bootMenuConfig = ''
      left = 30%
      top = 30%
      width = 40%
      height = 40%
      item_font = "DejaVu Sans Regular ${toString grubFontSize}"
      selected_item_font = "DejaVu Sans Regular ${toString grubFontSize}"
      item_color = "#cccccc"
      selected_item_color = "#ffffff"
      icon_width = 48
      icon_height = 48
      item_icon_space = 24
      item_height = 56
      item_padding = 8
      item_spacing = 16
      selected_item_pixmap_style = "select_*.png"
    '';
    terminalConfig = ''
      terminal-font: "DejaVu Sans Regular ${toString grubFontSize}"
    '';
  };
  services.mihomo.routing.proxyPublicSsh = true;
  mihomoKernel = "aster-core";
  services.mihomo.subscription = {
    enable = true;
    urlFile = config.sops.templates."mihomo/subscription-url".path;
  };
  sops.secrets."xray/subscription_path_token".sopsFile = config.sops-file.namespace "xray";
  sops.templates."mihomo/subscription-url" = {
    mode = "0400";
    content = "https://sub.${config.networking.domain}/${
      config.sops.placeholder."xray/subscription_path_token"
    }/aster.yaml";
  };

  # environment.isCN = true;
  environment.systemPackages = with pkgs; [
    efibootmgr
    bitwig
    proxmark3
  ];
  home-manager.users.tippy.programs.wineAudio = {
    enable = true;
    lowLatency.enable = true;
    bitwigPackage = bitwig;
  };
  home-manager.users.tippy.imports = [
    ({ hmModules, ... }: { imports = [ hmModules.services.pi-web ]; })
  ];
  home-manager.users.tippy.services.pi-web.enable = true;
  desktop.nvidia = {
    mode = "offload";
  };

  # services.create_ap = {
  #   enable = true;
  #   settings = {
  #     INTERNET_IFACE = "wlp4s0";
  #     WIFI_IFACE = "wlp4s0";
  #     SSID = "ARX8";
  #     PASSPHRASE = "qwertyut";
  #     # HIDDEN = 1;
  #     IEEE80211AX = 1;
  #     FREQ_BAND = 5;
  #   };
  # };
  # };

  # ============================================================================
  # ARX8 专用配置：第二块 2TB 磁盘 (Windows D盘) 挂载与游戏目录设置
  # ============================================================================
  fileSystems."/mnt/games" = {
    device = "/dev/disk/by-label/GAMES";
    fsType = "btrfs";
    options = [
      "defaults"
      "compress=zstd:1"
      "noatime"
      "discard=async"
      "space_cache=v2"
      "nofail"
      "x-systemd.automount"
      "x-systemd.device-timeout=5s"
    ];
  };

  # 自动创建 Steam 共享库及原神共享目录，保证权限归属 tippy:users 并开放给 Windows (0777)
  systemd.tmpfiles.rules = [
    "d /mnt/games 0777 tippy users -"
    "d /mnt/games/SteamLibrary 0777 tippy users -"
    "d /mnt/games/SteamLibrary/steamapps 0777 tippy users -"
    "d /mnt/games/SteamLibrary/steamapps/common 0777 tippy users -"
    "d '/mnt/games/Genshin Impact Game' 0777 tippy users -"
    "d /mnt/games/.temp 0777 tippy users -"
  ];

  # 将第二块游戏磁盘纳入系统月度 Btrfs 数据校验
  services.btrfs.autoScrub.fileSystems = [
    config.fileSystems."/nix".device
    "/mnt/games"
  ];

  # 声明式将原神（AAGL）的安装目录与下载缓存固定在 D 盘 (/mnt/games)
  system.activationScripts.set-genshin-game-path = {
    deps = [ "users" ];
    text = ''
            CFG_DIR="/persist/home/tippy/.local/share/anime-game-launcher"
            mkdir -p "$CFG_DIR"
            CFG_FILE="$CFG_DIR/config.json"
            if [ -f "$CFG_FILE" ]; then
              ${pkgs.jq}/bin/jq '
                .game.path.china = "/mnt/games/Genshin Impact Game" |
                .game.path.global = "/mnt/games/Genshin Impact Game" |
                .launcher.temp = "/mnt/games/.temp" |
                .game.wine.shared_libraries.wine = false |
                .game.wine.shared_libraries.gstreamer = false |
                .game.wine.winewayland = false
              ' "$CFG_FILE" > "$CFG_FILE.tmp" && mv "$CFG_FILE.tmp" "$CFG_FILE"
            else
              cat << 'EOF' > "$CFG_FILE"
      {
        "launcher": {
          "temp": "/mnt/games/.temp"
        },
        "game": {
          "path": {
            "global": "/mnt/games/Genshin Impact Game",
            "china": "/mnt/games/Genshin Impact Game"
          },
          "wine": {
            "language": "System",
            "winewayland": false,
            "shared_libraries": {
              "wine": false,
              "gstreamer": false
            }
          },
          "enhancements": {
            "gamescope": {
              "enabled": false
            }
          }
        }
      }
      EOF
            fi

            # 建立软链接作为双重保障（即使启动器重置为默认目录名，也直通第二块磁盘）
            if [ -d "$CFG_DIR/YuanShen" ] && [ ! -L "$CFG_DIR/YuanShen" ]; then
              rmdir "$CFG_DIR/YuanShen" 2>/dev/null || true
            fi
            if [ -d "$CFG_DIR/Genshin Impact" ] && [ ! -L "$CFG_DIR/Genshin Impact" ]; then
              rmdir "$CFG_DIR/Genshin Impact" 2>/dev/null || true
            fi
            ln -sfn "/mnt/games/Genshin Impact Game" "$CFG_DIR/YuanShen"
            ln -sfn "/mnt/games/Genshin Impact Game" "$CFG_DIR/Genshin Impact"
            ln -sfn "/mnt/games/.temp" "$CFG_DIR/temp"

            chown -hR tippy:users "$CFG_DIR"
    '';
  };
}
