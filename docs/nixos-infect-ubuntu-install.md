# Ubuntu 到 NixOS 的 `nixos-infect` 安装流程

本文记录本仓库在 Ubuntu 24.04 VPS 上使用锁定版本 `nixos-infect` 原位转换为完整 NixOS 的流程。目标是让另一位 AI 能够按步骤复现操作，并在每个会导致失联或写盘的阶段停下来核对事实。

## 适用范围与边界

- 仅在服务商允许安装 NixOS、并且用户明确授权重启和修改目标主机时执行。
- 本流程是**原位系统转换**：保留现有 ext4 分区和 UUID，不执行 Disko 分区、格式化或整盘 DD。
- `make deploy-reinstall-dd` 是另一条会覆盖整盘的流程，不要把它和本文混用。
- `nixos-infect` 会在 Ubuntu 根文件系统中安装 Nix、生成临时 NixOS 配置并安装 NixOS 启动项；重启后再用本仓库 flake 完成正式配置。
- 目标主机必须有可用的 root SSH 公钥登录。不要把密码、SOPS 私钥或其他 secret 写入命令行、文档、Nix 表达式或日志。

## 固定版本与所需工具

本文使用已经验证过的 `nixos-infect` commit：

```text
40f62a680bb0e8f2f607d79abfaaecd99d59401c
```

本机需要 `ssh`、`curl`、`nix`、`nixos-rebuild`、`sops` 和仓库的 SOPS age key。远端 Ubuntu 需要 root 权限、`curl` 或 `wget`、`bzip2`/`xz-utils`、`tar`、`iproute2`、`groupadd` 和 `useradd`。`nixos-infect` 会在无 swap 时创建临时 1 GiB swap，结束时关闭并删除它。

## 1. 只读采集事实

先用实际 IP 或已核实的 SSH 主机名连接，不要依赖旧的 SSH 别名猜测路径：

```sh
host=<host>
ssh -F /dev/null -p 22 -i "$HOME/.ssh/id_ed25519" \
  -o BatchMode=yes -o ConnectTimeout=12 root@<ip-or-host> \
  'cat /etc/os-release; uname -m; free -h; \
   test -d /sys/firmware/efi && echo FIRMWARE=EFI || echo FIRMWARE=BIOS; \
   lsblk -e7 -o NAME,PATH,SIZE,TYPE,FSTYPE,LABEL,UUID,MOUNTPOINTS,PARTLABEL; \
   findmnt -rn -o SOURCE,FSTYPE,TARGET; ip -brief address; \
   ip route; ip -6 route'
```

必须记录并确认：

- OS 是受支持的 Ubuntu/Debian 系统，root SSH key 登录正常。
- 整盘设备路径，例如 `/dev/sda`；绝不能把 `/dev/sda1` 误当整盘。
- 根、`/boot`、`/boot/efi` 的 UUID、文件系统和挂载关系。
- BIOS/UEFI 启动方式；本文的 BIOS 配置使用 GRUB 写入整盘。
- 网卡名、IPv4/IPv6 地址、前缀和网关。重启后的 NixOS 必须使用这些实测值。
- 内存、CPU 和磁盘可用空间。小内存机器要保留足够空间给临时 swap 和 Nix closure。

如果任何一项不确定，停止，不要运行 `nixos-infect`。

## 2. 为原有分区创建 NixOS 适配模块

Ubuntu 云镜像通常已有独立 `/boot` 和 `/boot/efi`，而仓库的云模块默认是 Disko/Btrfs。原位转换必须显式禁用 Disko 和自动扩分，并声明实测 UUID：

```nix
{ lib, ... }:
{
  disko.enableConfig = lib.mkForce false;
  cloud.btrfsSwapPartition.enable = false;
  # optimize.minimal.nix uses mkForce false, so use a higher-priority override.
  zramSwap.enable = lib.mkOverride 0 true;
  boot.growPartition = false;

  fileSystems = {
    "/" = {
      device = "/dev/disk/by-uuid/<root-uuid>";
      fsType = "ext4";
      options = [ "noatime" ];
      neededForBoot = true;
    };
    "/boot" = {
      device = "/dev/disk/by-uuid/<boot-uuid>";
      fsType = "ext4";
      neededForBoot = true;
    };
    "/boot/efi" = {
      device = "/dev/disk/by-uuid/<efi-uuid>";
      fsType = "vfat";
      options = [ "umask=0077" ];
    };
  };

  boot.loader.grub = {
    enable = true;
    device = "<whole-disk>";
    efiSupport = false;
    efiInstallAsRemovable = false;
  };
}
```

Import this module from `nixos/hosts/<host>/default.nix`. Do not copy UUIDs from another host unless the read-only `lsblk` check proves they are identical.

The module also explicitly enables zram because the affected host explicitly imports `optimize.minimal`, which otherwise forces zram off. A physical swap partition from the Ubuntu image must not be declared unless it was actually observed.

## 3. Prepare a temporary bootstrap configuration

Before running infect, upload the host-specific `nixos/hosts/<host>/infect-bootstrap.nix` to `/root/<host>-infect-bootstrap.nix` on the Ubuntu host. It contains only enough configuration to boot the generated NixOS and keep SSH reachable. The host-specific file must override the generated root filesystem device with the observed UUID, declare the independent `/boot` and `/boot/efi` mounts, disable partition growth, configure GRUB for the observed BIOS boot, enable zram and QEMU Guest Agent, and restore the observed static network.

```nix
{ lib, ... }:
{
  networking = {
    useDHCP = false;
    dhcpcd.enable = false;
    interfaces.eth0 = {
      ipv4.addresses = [
        { address = "<ipv4>"; prefixLength = <ipv4-prefix>; }
      ];
      ipv6.addresses = [
        { address = "<ipv6>"; prefixLength = <ipv6-prefix>; }
      ];
    };
    defaultGateway = "<ipv4-gateway>";
    defaultGateway6 = {
      address = "<ipv6-gateway>";
      interface = "eth0";
    };
  };

  fileSystems."/" = lib.mkForce {
    device = "/dev/disk/by-uuid/<root-uuid>";
    fsType = "ext4";
  };
  fileSystems."/boot" = {
    device = "/dev/disk/by-uuid/<boot-uuid>";
    fsType = "ext4";
  };
  fileSystems."/boot/efi" = {
    device = "/dev/disk/by-uuid/<efi-uuid>";
    fsType = "vfat";
    options = [ "umask=0077" ];
  };
  boot.loader.grub = {
    enable = true;
    device = "<whole-disk>";
    efiSupport = false;
    efiInstallAsRemovable = false;
  };
}
```

The example above is illustrative only; use the checked-in host file so that the actual interface, IP addresses, gateways and UUIDs are not accidentally mixed between hosts. The bootstrap file is temporary and is not a substitute for the full host module in the repository.

## 4. Run the pinned infect script

Upload the pinned script and run it with `NIXOS_IMPORT`. `NO_REBOOT=1` leaves the final reboot under operator control so the generated files can be checked first:

```sh
curl -fsSL \
  'https://raw.githubusercontent.com/elitak/nixos-infect/40f62a680bb0e8f2f607d79abfaaecd99d59401c/nixos-infect' \
  -o /tmp/nixos-infect
chmod 0700 /tmp/nixos-infect
scp -i "$HOME/.ssh/id_ed25519" /tmp/nixos-infect \
  root@<ip-or-host>:/root/nixos-infect

ssh -i "$HOME/.ssh/id_ed25519" root@<ip-or-host> \
  'chmod 0700 /root/nixos-infect && \
   NIX_CHANNEL=nixos-25.11 NIXOS_IMPORT=/root/<host>-infect-bootstrap.nix \
   NO_REBOOT=1 /root/nixos-infect'
```

The script's channel variable is `NIX_CHANNEL` (not `NIXOS_CHANNEL`) in this pinned revision. Use:

```sh
NIX_CHANNEL=nixos-25.11 NIXOS_IMPORT=/root/<host>-infect-bootstrap.nix \
NO_REBOOT=1 /root/nixos-infect
```

Check that `/etc/nixos/configuration.nix`, `/etc/nixos/hardware-configuration.nix`, the Nix system profile and `/boot/grub/grub.cfg` were generated. Do not run a full repository switch while Ubuntu is still running. Then reboot once:

```sh
ssh -i "$HOME/.ssh/id_ed25519" root@<ip-or-host> 'sync; systemctl reboot'
```

Wait for SSH to disconnect and return. If it does not return, use the provider console; do not repeatedly run infect.

## 5. Install the repository configuration

After SSH returns, first verify the new system without changing anything:

```sh
ssh -i "$HOME/.ssh/id_ed25519" root@<ip-or-host> \
  'cat /etc/os-release; readlink -f /run/current-system; \
   findmnt -rn -o SOURCE,FSTYPE,TARGET --target /; \
   findmnt -rn -o SOURCE,FSTYPE,TARGET --target /boot; \
   findmnt -rn -o SOURCE,FSTYPE,TARGET --target /boot/efi; \
   ip -brief address; ip route; swapon --show'
```

Inject the SOPS age identity without printing it. The repository uses `/persist/var/lib/sops-nix/key` when global persistence is enabled:

```sh
ssh -i "$HOME/.ssh/id_ed25519" root@<ip-or-host> \
  'install -d -o root -g root -m 0700 /persist/var/lib/sops-nix && \
   umask 077 && cat > /persist/var/lib/sops-nix/key && \
   chown root:root /persist/var/lib/sops-nix/key && \
   chmod 0600 /persist/var/lib/sops-nix/key' \
  < /var/lib/sops-nix/key
```

Build and deploy from the repository using a `path:` flake so untracked host files are visible during this operation:

```sh
flake="path:$(pwd)"
nix build --no-update-lock-file --no-link \
  "$flake#nixosConfigurations.<host>.config.system.build.toplevel" -L

NIX_SSHOPTS='-p 22 -i /home/tippy/.ssh/id_ed25519 \
  -o BatchMode=yes -o ConnectTimeout=15' \
nixos-rebuild switch --no-write-lock-file --no-reexec --use-substitutes \
  --flake "$flake#<host>" --target-host root@<ip-or-host> -L
```

If activation exits nonzero, inspect the remote `/run/current-system` and systemd journal before retrying. A new generation can be active even when an unrelated service reload failed; do not assume success without the checks below.

## 6. Required acceptance checks

Run all checks against the remote host:

```sh
cat /etc/os-release
readlink -f /run/current-system
findmnt -rn -o SOURCE,FSTYPE,TARGET --target /
findmnt -rn -o SOURCE,FSTYPE,TARGET --target /boot
findmnt -rn -o SOURCE,FSTYPE,TARGET --target /boot/efi
swapon --show
ip -brief address
ip route show default
ip -6 route show default
systemctl is-active sshd
systemctl is-active qemu-guest-agent
systemctl is-active systemd-networkd || true
systemctl is-active sops-install-secrets
systemctl --failed --no-legend --plain
```

Also verify:

- The current generation path is the one just built and the GRUB menu contains NixOS entries.
- Root, `/boot` and `/boot/efi` use the observed UUIDs; no `SWAP` partition label was invented.
- The static IPv4/IPv6 addresses and both default routes match the provider facts.
- `/persist/var/lib/sops-nix/key` is `root:root` mode `0600`; never print its contents.
- Required service-specific units are active. A timer-triggered oneshot may show `inactive (dead)` after a successful run; inspect `Result=success` and its timer instead of treating that as failure.
- `systemctl --failed` is empty. If a switch reports a D-Bus reload timeout but the new generation, D-Bus bus and all critical services are healthy, record the warning separately and do not blindly restart D-Bus.

## 7. Residual Ubuntu files

`nixos-infect` is not a block-device rewrite. It can leave the former Ubuntu tree under `/old-root` and old Ubuntu kernel files on `/boot`. On tyo1, `/old-root` was about 1.9 GiB and contained `/old-root/usr/bin/apt`, `/old-root/usr/bin/dpkg` and `/old-root/var/lib/dpkg`; the active root had no APT/dpkg database, and GRUB contained only NixOS menu entries.

After the new system has booted and passed acceptance checks, inspect residuals read-only:

```sh
findmnt -T /old-root || true
du -xsh /old-root /boot/* 2>/dev/null
grep -E 'Ubuntu|6\.8\.0|linux-image' /boot/grub/grub.cfg || true
```

Do not delete `/old-root` or old `/boot` files until the user confirms that rollback data is no longer needed and the active GRUB/NixOS generations are verified. Cleanup is a separate, explicitly authorized operation.

## 8. Recovery rules

- Never run DD, Disko, `mkfs`, `wipefs`, or partitioning commands in this flow.
- If the first NixOS reboot loses SSH, stop and use the provider console to inspect the booted generation, network interface, mounts and GRUB; do not run infect a second time.
- If the full flake build fails, fix the repository or missing SOPS input before changing the remote machine.
- If SOPS activation fails because the age key is missing, copy only the key file through SSH stdin and restart `sops-install-secrets.service`; never put a plaintext secret in Nix or logs.
- Never use `git add`, `git commit`, `git reset`, or broad cleanup as part of deployment unless the user separately asks for it.
