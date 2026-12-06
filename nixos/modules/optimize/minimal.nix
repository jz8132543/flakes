{
  config,
  options,
  inputs,
  lib,
  self,
  pkgs,
  modulesPath,
  ...
}:
let
  cfg = config.environment.minimal;
  mkTop = lib.mkOverride 0;
in
{
  imports = [
    # ./cpu.nix
    (modulesPath + "/profiles/headless.nix")
    (modulesPath + "/profiles/minimal.nix")
    # (modulesPath + "/profiles/perlless.nix")
    ./disk-reliability.nix
  ];

  config = lib.mkMerge [
    { environment.minimal = lib.mkDefault true; }
    (lib.mkIf cfg {
      # 1. 核心系统特性精简
      documentation = {
        enable = lib.mkForce false;
        man.enable = lib.mkForce false;
        doc.enable = lib.mkForce false;
        info.enable = lib.mkForce false;
        nixos.enable = lib.mkForce false;
      };
      # `/nix/var/nix/profiles/system/sw/bin/bash`. If we force all packages away,
      # that path is missing and the install fails.
      # environment.systemPackages = lib.mkForce [ pkgs.bashInteractive ];
      # environment.defaultPackages = lib.mkForce [ ];
      system.disableInstallerTools = lib.mkForce true;

      # 2. Btrfs 额外优化
      # 在弱机上关闭压缩和 flush-on-commit，减少 btrfs-endio 在写回路径上的 CPU 消耗。
      services.btrfs.autoScrub.enable = lib.mkForce false;
      systemd.timers.btrfsBalance.enable = lib.mkForce false;
      systemd.services.btrfsBalance.enable = lib.mkForce false;
      services.easytierMesh.lowResource = true;

      # 3. 保留 self 注册表项，供 Flake 指标读取，但重写 to 指向远端，避免将整个源码闭包(377MB)打包进系统
      nix.registry = lib.mkForce {
        nixpkgs.to = {
          type = "github";
          owner = "NixOS";
          repo = "nixpkgs";
          rev = inputs.nixpkgs.rev;
        };
        self = {
          flake = self;
          to = {
            type = "github";
            owner = "jz8132543";
            repo = "flakes";
          }
          // (if (self.rev or null) != null then { inherit (self) rev; } else { ref = "main"; });
        };
      };
      # nix.nixPath has been renamed to nix.settings.nix-path
      nix.settings.nix-path = lib.mkForce [ ];
      nixpkgs.flake = {
        setNixPath = lib.mkForce false;
        setFlakeRegistry = lib.mkForce false;
      };

      # 4. Nix 运行环境优化与激进 GC
      nix.settings = {
        keep-outputs = lib.mkForce false;
        keep-derivations = lib.mkForce false;
      };
      nix.gc = {
        automatic = lib.mkDefault true;
        dates = lib.mkDefault "daily";
        options = lib.mkDefault "--delete-older-than 1d";
      };

      boot.loader.grub.configurationLimit = lib.mkForce 2;
      boot.loader.systemd-boot.configurationLimit = lib.mkForce 2;

      # 每次切换系统（无论是本地构建还是 colmena 等远程推送）后执行：
      # 1. 动态判断启用的 bootloader (grub / systemd-boot) 读取其 configurationLimit 值
      # 2. 独立使用顶部环境变量 NIX_GC_A，低于 A 时清理旧代数；不再复用推送中应急 GC 的 B
      # 3. 如果空间充足，则修剪保留最新的 limit 个 generation，并立即触发 GC 回收旧代数
      system.activationScripts.pruneOldGenerationsAndGc =
        let
          grubCfg = config.boot.loader.grub;
          systemdBootCfg = config.boot.loader.systemd-boot;
          limit =
            if grubCfg.enable && (grubCfg.configurationLimit != null) then
              grubCfg.configurationLimit
            else if systemdBootCfg.enable && (systemdBootCfg.configurationLimit != null) then
              systemdBootCfg.configurationLimit
            else
              2;
          postDeployMinFreeBytes = lib.toInt config.environment.variables.NIX_GC_A;
        in
        {
          supportsDryActivation = false;
          text = ''
            # 仅在正常运行的系统切换（switch）时执行清理，严禁在初始安装、disko 制作镜像或 chroot 环境中执行 GC
            if [ -e /run/booted-system ] && [ -e /run/current-system ] && [ -z "$NIXOS_INSTALL_BOOTLOADER" ] && [ -e /nix/var/nix/profiles/system ]; then
              FREE_BYTES=$(${pkgs.coreutils}/bin/df -B1 --output=avail /nix/store 2>/dev/null | ${pkgs.coreutils}/bin/tail -n 1 | ${pkgs.coreutils}/bin/tr -d ' ')
              THRESHOLD_BYTES=${toString postDeployMinFreeBytes}

              if [ -n "$FREE_BYTES" ] && [ "$FREE_BYTES" -lt "$THRESHOLD_BYTES" ]; then
                echo "[auto-gc] Free disk space ($FREE_BYTES bytes) is below post-deploy threshold A ($THRESHOLD_BYTES bytes)!"
                echo "[auto-gc] Purging ALL older system generations..."
                ${config.nix.package}/bin/nix-env -p /nix/var/nix/profiles/system --delete-generations old || true
              else
                echo "[auto-gc] Free disk space is healthy. Keeping latest ${toString limit} generations..."
                ${config.nix.package}/bin/nix-env -p /nix/var/nix/profiles/system --delete-generations +${toString limit} || true
              fi

              echo "[auto-gc] Collecting garbage..."
              ${config.nix.package}/bin/nix-collect-garbage || true
            fi
          '';
        };

      # 5. 禁用不必要的硬件固件 (针对虚拟机优化)
      hardware.enableRedistributableFirmware = lib.mkForce false;

      # 6. 禁用 GUI 相关依赖与服务
      fonts.fontconfig.enable = lib.mkForce false;
      services.xserver.enable = lib.mkForce false;
      xdg.icons.enable = lib.mkForce false;
      xdg.sounds.enable = lib.mkForce false;

      # 7. 强制替换重型工具为最小化版本
      programs.git.package = lib.mkForce pkgs.gitMinimal;
      # programs.nix-index.enable = lib.mkForce false;
      # programs.tmux.enable = lib.mkForce false;
      # programs.mtr.enable = lib.mkForce false;
      # programs.traceroute.enable = lib.mkForce false;
      # programs.nh.enable = lib.mkForce false;
      # programs.nix-ld.enable = lib.mkForce false;
      # programs.bash.vteIntegration = lib.mkForce false;

      # 8. 移除非必要服务
      services.fail2ban.enable = lib.mkForce false;
      security.polkit.enable = lib.mkForce false;
      services.eternal-terminal.enable = lib.mkForce false;
      services.restic.backups = lib.mkForce { };

      # 9. 使用 Bash；Python/Perl 若仍被服务引用，不能仅靠禁用 shell 移除。
      programs.fish.enable = lib.mkForce false;
      # programs.zsh.enable = lib.mkForce false;
      # programs.mosh.enable = lib.mkForce false;
      # programs.command-not-found.enable = lib.mkForce false;

      boot.enableContainers = lib.mkForce false;
      security.rtkit.enable = lib.mkForce false;
      zramSwap.enable = lib.mkForce false;
      # services.tailscale.enable = false;
      # systemd.services.tailscale-setup.enable = false;

      # 限制 Journald 内存占用
      services.journald.settings.Journal = {
        SystemMaxUse = lib.mkForce "10M";
        RuntimeMaxUse = lib.mkForce "10M";
      };
      services.earlyoom.enable = true;

      # Upstream reloadIfChanged reloads logind safely when this trigger changes.
      # systemd.services.systemd-logind.restartTriggers = [
      #   config.environment.etc."systemd/logind.conf".source
      # ];

      users.defaultUserShell = lib.mkForce pkgs.bashInteractive;
      users.users.tippy.shell = lib.mkForce pkgs.bashInteractive;

      # Keep the real Vim from baseline-apps, without nvf/neovim aliases.
      programs.nvf.enable = lib.mkForce false;
      programs.neovim.enable = lib.mkForce false;
      environment.sessionVariables = {
        EDITOR = lib.mkForce "vim";
        VISUAL = lib.mkForce "vim";
      };

      home-manager.users.tippy = {
        #   home.packages = lib.mkForce [ ];
        #   home.file = lib.mkForce { };
        #   xdg.configFile = lib.mkForce { };
        #   home.sessionVariables = lib.mkForce { };
        programs = {
          bash.enable = true;
          fish.enable = lib.mkForce false;
          neovim.enable = lib.mkForce false;
          man.enable = lib.mkForce false;
          #     git.enable = lib.mkforce false;
          #     delta.enable = lib.mkforce false;
          #     fish.enable = lib.mkforce false;
          #     zsh.enable = lib.mkforce false;
          #     tmux.enable = lib.mkforce false;
          #     neovim.enable = lib.mkforce false;
          #     gpg.enable = lib.mkforce false;
          #     direnv.enable = lib.mkforce false;
          #     fzf.enable = lib.mkforce false;
          #     zoxide.enable = lib.mkforce false;
          #     eza.enable = lib.mkforce false;
          #     bat.enable = lib.mkforce false;
          atuin.enable = lib.mkForce false;
          #     starship.enable = lib.mkforce false;
          #     skim.enable = lib.mkforce false;
        };
        manual = {
          html.enable = lib.mkForce false;
          manpages.enable = lib.mkForce false;
          json.enable = lib.mkForce false;
        };
        services.gpg-agent.enable = lib.mkForce false;
      };

      services.bpftune.enable = lib.mkForce false;
      services.irqbalance.enable = lib.mkForce false;

      boot.kernel.sysctl = {
        # 尽早回写，减少突然一大波刷盘
        "vm.dirty_background_bytes" = mkTop (16 * 1024 * 1024); # 16 MiB
        "vm.dirty_bytes" = mkTop (64 * 1024 * 1024); # 64 MiB

        # 尽早回写，减少突然一大波刷盘
        "vm.dirty_writeback_centisecs" = mkTop 1500; # 15 秒
        "vm.dirty_expire_centisecs" = mkTop 3000; # 30 秒
        # \"vm.overcommit_memory\" = 0;
        "vm.overcommit_ratio" = mkTop 98; # 允许使用 100% 内存
        "vm.swappiness" = mkTop 8; # 减少 swap 使用
        "vm.min_free_kbytes" = mkTop 16384; # 保留 16MB 作为内核处理网卡中断的绝对底线
        "vm.watermark_scale_factor" = mkTop 200; # 保持高灵敏度，让系统在可用内存跌到 20MB 左右时就悄悄启动 kswapd 进行后台平滑回收，避免撞到 16MB 的死线。
        # 增大 vma 大小限制，适配 100G 内存需求
        "vm.max_map_count" = mkTop 2000000;
      };
      # 限制 VM 内部 I/O 抢占，并禁用透明大页提升稳定性
      boot.kernelParams = [
        "elevator=mq-deadline"
        "transparent_hugepage=never"
      ];

      # 针对虚拟化磁盘使用 mq-deadline 调度器，恢复默认预读
      services.udev.extraRules = ''
        ACTION=="add|change", KERNEL=="vd[a-z]*", ATTR{queue/scheduler}="mq-deadline"
      '';

      # ── 虚拟化增强 ────────────────────────────────────────────────
      # 1. 启用 virtio-rng 解决加密握手熵值瓶颈
      # 2. 移除 virtio-balloon 驱动 (防止宿主机回收内存导致 Guest 突然卡顿)
      boot.kernelModules = [ "virtio_rng" ];
      services.haveged.enable = true;

      #       # --- 激进资源优化 (针对极低资源服务器如 tyo0) ---
      #
      #       # 1. 内存回收优化 (基于脚本以防内核不支持)
      #       boot.kernel.sysctl = {
      #         "vm.vfs_cache_pressure" = lib.mkForce 200;
      #         "vm.swappiness" = lib.mkForce 100;
      #         "vm.dirty_ratio" = lib.mkForce 10;
      #         "vm.dirty_background_ratio" = lib.mkForce 5;
      #       };
      #
      #       systemd.services.tune-mglru = {
      #         description = "Enable MGLRU if supported by kernel";
      #         after = [ "systemd-sysctl.service" ];
      #         wantedBy = [ "multi-user.target" ];
      #         serviceConfig = {
      #           Type = "oneshot";
      #           TimeoutStartSec = "60s";
      #         };
      #         script = ''
      #           if [ -f /sys/kernel/mm/lru_gen/enabled ]; then
      #             echo 5 > /sys/kernel/mm/lru_gen/enabled
      #           elif [ -f /proc/sys/vm/lru_gen_enabled ]; then
      #             echo 5 > /proc/sys/vm/lru_gen_enabled
      #           fi
      #           exit 0
      #         '';
      #       };
      # 2. 禁用透明大页 (THP)
      # 在超售严重的 VPS 上，THP 往往会导致严重的内存碎片和 Guest 停顿。

      # 3. CPU 转发加速 (Flow Offload)
      # 利用 nftables 将已建立的连接从 Linux 网络栈卸载，极大降低加密代理转发时的 CPU 负载。
      systemd.services.apply-flow-offload = {
        description = "Apply nftables flow offload at runtime";
        after = [
          "network-online.target"
          "nftables.service"
        ];
        wants = [
          "network-online.target"
          "nftables.service"
        ];
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          TimeoutStartSec = "60s";
        };
        path = [
          pkgs.nftables
          pkgs.iproute2
          pkgs.gawk
          pkgs.gnugrep
        ];
        script = ''
          # 尝试获取外网网卡
          IFACE=$(ip -4 route get 1.1.1.1 2>/dev/null | grep -oP 'dev \K\S+' || true)
          [ -z "$IFACE" ] && IFACE=$(ip link show | grep -v "lo" | awk -F': ' '/^[0-9]+: / {print $2; exit}' | tr -d ' ')

          if [ -n "$IFACE" ]; then
            echo "Applying flow offload on $IFACE"
            nft -f - <<EOF || true
            table inet minimal-optimize {
              flowtable f {
                hook ingress priority 0
                devices = { $IFACE }
              }
              chain forward {
                type filter hook forward priority 0; policy accept;
                ct state established flow add @f
              }
            }
          EOF
          else
            echo "No suitable interface found for flow offload."
          fi
          exit 0
        '';
      };
    })
    # Minimal hosts can explicitly opt into DN42 when its modules are imported.
    (lib.optionalAttrs (options.services ? dn42) {
      services.dn42.enable = lib.mkIf cfg (lib.mkDefault false);
    })
  ];
}
