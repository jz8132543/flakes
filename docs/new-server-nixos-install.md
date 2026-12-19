# 新服务器 NixOS 安装流程

本文记录将新购服务器纳入本仓库并安装 NixOS 的完整流程，包括硬件采集、主机命名、Terraform/DN42 数据、NixOS 配置、按内存选择安装方式、SOPS key 注入、启动验证和常见故障恢复。

## 安装方式选择

- 可用内存约为 1 GiB 或更多时，优先使用 `nixos-anywhere`。约 1 GiB 的机器通常也能使用；如果 kexec 安装器或分区工具因内存不足失败，再改用下文的 `deploy-reinstall-dd`。
- 明显低于 1 GiB 时，优先使用 `make deploy-reinstall-dd`。它在本机准备系统镜像并通过 SSH 流式写入远端磁盘，避免在目标机 RAM 中同时容纳 kexec 安装器、分区工具和系统闭包。
- 两种方式都会覆盖目标系统盘。安装前必须通过远端 `lsblk` 确认整盘设备，不能把分区（例如 `/dev/vda1`）当作整盘传入。

## 1. 采集远端信息

先确认项目中的 SSH host 规则不会把裸 IP 导入代理链。排查连接时可以用 `-F /dev/null` 绕过本机 SSH 配置，再显式提供密钥、端口和目标 IP。不要把密码写入 shell 命令、环境变量、脚本、Terraform 或日志；优先配置 SSH 公钥。

```sh
ssh -F /dev/null \
  -o BatchMode=yes -o ConnectTimeout=10 \
  -i ~/.ssh/id_ed25519 -p <ssh-port> root@<ip> \
  'hostnamectl; lscpu; free -h; lsblk -e7 -o NAME,PATH,SIZE,TYPE,FSTYPE,MOUNTPOINTS,MODEL; lspci -nn; ip -br link; ip -j address; ip -j route; cat /etc/os-release'
```

至少记录以下项目：

- CPU 架构、CPU 核数和实际可用内存，用于选择安装方式和设置 `environment.networkTune`。
- 系统盘的整盘路径、容量、现有分区和文件系统。安装配置中 `utils.disk` 必须使用经核对的整盘路径。
- 网卡名称、MAC 地址、IPv4/IPv6 地址、前缀长度、网关和路由。重装后要用 NixOS 配置恢复可达网络。
- UEFI/BIOS 启动方式、DMI/虚拟化类型、`lspci` 设备和驱动模块。
- SSH 端口及新系统需要监听的端口。目标端口要能从部署端和安装器网络到达。

如果要按城市使用 IATA 三字码命名，先核实服务器所在地（结合服务商信息、反向 DNS 或可信 IP 地理信息），并在 `nixos/hosts/`、`flake/hosts.nix` 和 `terraform/hosts.tf` 中检查名字及数字后缀没有冲突。不要仅根据 IP 段猜城市。

## 2. 配置 Terraform 与生成数据

在 `terraform/hosts.tf` 增加主机：

- 主机属性名必须和 NixOS 主机名完全相同。
- 按现有结构设置 DNS A/AAAA 记录及端点。
- 如果主机加入 DN42，为其分配唯一 `host_indices`，不要复用已有节点索引。
- 不把 Terraform apply 或包含密码的命令交给自动化代理执行，除非用户在当前任务明确授权。

用户完成 Terraform 部署后，使用仓库既有的输出提取流程更新 `lib/data/data.json` 和需要的生成文件。`lib/data/data.json` 是生成结果，不要手工补写主机索引、DN42 地址或 peer 数据。

安装前检查生成数据里存在新主机及其预期的 `host_indices`、DN42 v4/v6 地址和 mesh 配置。缺少主机条目时，DN42 模块可能无法求出有效 `hostIndex`，或退回不适用的默认值；此时停止安装，先让 Terraform 输出提取完成。

若修改了 Terraform 主机键（例如把 `iad0` 更名为 `sjc2`），必须由用户再次部署 Terraform 并刷新生成数据。只改 Nix 文件名或目录名并不会改 Terraform state、DNS 记录或 `lib/data/data.json`。

## 3. 添加 NixOS 主机

通常需要这些文件和注册项：

```text
flake/hosts.nix
terraform/hosts.tf
nixos/hosts/<host>/default.nix
nixos/hosts/<host>/hardware-configuration.nix
```

- 在 `flake/hosts.nix` 的 `hostDefinitions` 中按 `tyo0 = "x86_64-linux";` 的格式登记主机名和架构。NixOS、Colmena 和 Hydra 共用这份清单，单独创建目录不会导出主机。
- `nixos/profiles/server.nix` 提供可按顺序组合的服务器模块和参数。桌面主机使用 `nixos/profiles/desktop.nix`，独立 Home Manager 配置在 `flake/home-manager.nix` 注册。
- 用 `nix build --no-update-lock-file --no-link .#checks.x86_64-linux.host-inventory-test` 检查主机清单与输出是否一致。
- `default.nix` 参考用途和硬件相似的现有主机（例如云服务器参考 `tyo0`），只复用适用的模块，不盲目照抄旧机器的内存、CPU、带宽和设备参数。
- 硬件配置按采集结果选择内核模块、平台、磁盘、启动方式和网络设备名称。
- 静态公网地址、前缀长度、网关和必要内网地址要与重装前实测配置一致；错误的网卡名或路由会导致重启后失联。
- 使用仓库云主机 Disko 配置时，检查 `utils.disk` 指向确认过的目标整盘，并确认其分区方案符合该机器的启动方式。
- 新主机需要 SSH 可恢复访问：检查 `services.openssh.ports`、防火墙及提供商侧 ACL。若初始端口是自定义端口，确认新系统继续开放它。

Git-backed flake 不包含未跟踪文件。新增主机文件尚未提交时，使用 path flake 求值/构建，例如：

```sh
nix eval --no-update-lock-file --raw \
  "path:$(pwd)#nixosConfigurations.<host>.config.system.build.toplevel.drvPath"
```

完整验证主机属性和配置能求值，再构建系统闭包：

```sh
nix build --no-link --no-update-lock-file \
  "path:$(pwd)#nixosConfigurations.<host>.config.system.build.toplevel" -L
```

使用 `--flake .#<host>` 前，确认主机注册和所有被引用文件都在 Git flake source 中。Git flake 忽略未跟踪的主机目录；`Did you mean ...` 且列表中没有新主机时，先检查注册表、文件状态和实际 flake source，不要继续分区阶段。

## 4. 准备 SOPS key

本仓库启用全局持久化时，SOPS-nix 在目标机使用：

```text
/persist/var/lib/sops-nix/key
```

本机已有 SOPS identity 的常见源路径是 `/var/lib/sops-nix/key`。传输私钥前检查文件存在并限制权限：

```sh
chmod 600 /var/lib/sops-nix/key
```

不得 `cat`、`echo`、打印、复制进命令参数、提交或写入 Nix store。不要把私钥放入 Terraform、Nix 表达式、Git、shell history 或构建日志。不要为每台新机器另造身份，除非用户明确要求并按仓库 SOPS recipient 流程更新加密文件。

注意区分两种 key：`/persist/var/lib/sops-nix/key` 是 age 解密身份；`/home/tippy/.ssh/id_ed25519` 是 `secrets/common.yaml` 中由该身份解密出的用户 SSH 私钥。安装 age key 不会自动保证 Home Manager 已经生成用户 SSH 私钥。

本仓库把 `ssh/id_ed25519` 定义为系统级 SOPS secret，目标路径是 `/home/tippy/.ssh/id_ed25519`，属主 `tippy:users`、权限 `0400`。不要只依赖 Home Manager 的用户级 SOPS activation：系统开机时 user systemd 可能尚未运行，Home Manager 激活会跳过用户 SOPS 服务。Home Manager 负责安装公钥；系统级 SOPS 服务负责将解密后的私钥安全写进用户目录。

### 随 `nixos-anywhere` 首次启动前注入（推荐）

`nixos-anywhere --extra-files` 将目录内容递归复制到新系统根目录 `/`。在本机建立权限受限的临时目录，把 key 放到与目标绝对路径对应的相对路径中：

```sh
extra_dir=$(mktemp -d /tmp/nixos-anywhere-extra.XXXXXX)
chmod 700 "$extra_dir"
install -D -m 600 /var/lib/sops-nix/key \
  "$extra_dir/persist/var/lib/sops-nix/key"
```

将 `--extra-files "$extra_dir"` 加到 `nixos-anywhere` 命令。安装完成并确认目标启动后，立即删除该临时目录；不要让它进入仓库或长期缓存。传输完还要在目标上核对文件存在、属主为 root、权限为 `0600`，不读取 key 内容。

若 NixOS-anywhere 已经执行过 kexec，后续用 `--phases disko,install,reboot` 时仍传入 `--extra-files`。这会在首次安装根文件系统时放入 key，不必为了注入 key 再 kexec 一次。

### 重启后传输（备用）

如果无法通过 `--extra-files` 注入，系统重启后可用 SSH stdin 传输，避免把私钥放进命令行参数或终端输出：

```sh
ssh -F /dev/null -i ~/.ssh/id_ed25519 -p <ssh-port> root@<ip> \
  'install -d -o root -g root -m 0700 /persist/var/lib/sops-nix &&
   umask 077 &&
   cat > /persist/var/lib/sops-nix/key &&
   chown root:root /persist/var/lib/sops-nix/key &&
   chmod 0600 /persist/var/lib/sops-nix/key' \
  < /var/lib/sops-nix/key
```

命令中只有文件路径，没有 key 内容。执行前确认远端地址、SSH 端口和目标主机名，避免把私钥传给错误服务器。

## 5. 使用 nixos-anywhere（约 1 GiB 及以上）

安装前最后核对：

1. `root@<ip>` 的 SSH 公钥登录正常，身份文件明确。
2. 目标主机名同时存在于 flake 主机注册、NixOS 主机目录、Terraform 配置和已刷新生成数据。
3. 系统完整求值/构建成功；无缺失 DN42 数据、错误磁盘或缺失硬件参数。
4. 在目标上再检查一次 `lsblk`，确认 `utils.disk` 对应整盘确为要覆盖的盘。
5. 本机 SOPS key 存在且权限受限；已准备 extra-files staging 目录。
6. 确认 SSH 首次连接端口、kexec 后端口以及目标防火墙规则。kexec 安装器通常在端口 22 提供 SSH，即使原系统监听自定义端口；用 `--post-kexec-ssh-port` 明确指定并验证可达性。

示例：

```sh
host=<host>
ip=<target-ip>
port=<current-ssh-port>
extra_dir=$(mktemp -d /tmp/nixos-anywhere-extra.XXXXXX)
chmod 700 "$extra_dir"
install -D -m 600 /var/lib/sops-nix/key \
  "$extra_dir/persist/var/lib/sops-nix/key"

nix run --no-update-lock-file .#nixos-anywhere -- \
  --flake "path:$(pwd)#${host}" \
  --target-host "root@${ip}" \
  -i "$HOME/.ssh/id_ed25519" \
  --ssh-port "$port" \
  --post-kexec-ssh-port 22 \
  --ssh-option ProxyCommand=none \
  --copy-host-keys \
  --extra-files "$extra_dir" \
  -L

rm -rf -- "$extra_dir"
```

上例用 `path:` flake，让未跟踪的新主机文件也可见；前提是该主机已经在当前 `flake/hosts.nix` 注册。若 kexec 环境已经启动，避免重复执行 `kexec`，改用：

```sh
nix run --no-update-lock-file .#nixos-anywhere -- \
  --flake "path:$(pwd)#${host}" \
  --target-host "root@${ip}" \
  -i "$HOME/.ssh/id_ed25519" \
  --ssh-port 22 \
  --extra-files "$extra_dir" \
  --phases disko,install,reboot \
  --copy-host-keys \
  -L
```

`disko` 阶段会卸载并重建配置声明的磁盘分区，随后格式化目标文件系统；这是数据破坏操作。不要在属性解析、目标闭包构建或机器事实采集报错后盲目重试分区。先确认 kexec 是否已启动、SSH 当前端口和 `lsblk`；只有确认配置正确后才运行 `disko,install,reboot`。

如果安装失败发生在 kexec 之后但 disko 之前，磁盘一般尚未重分区；通过 kexec SSH 端口登录并检查分区。确认 host attribute 与完整闭包可求值后，可以跳过 kexec 继续安装。若需要回到原系统，必须由用户决定是否重启，避免丢失现场状态。

`--copy-host-keys` 可保留安装前 SSH host key，避免因重装导致 known_hosts 指纹变化。若没有复制旧 host key，重装后指纹改变是预期现象；应通过可信控制台/已核实 IP 确认新指纹，再针对该 `host:port` 更新 known_hosts，不要关闭所有主机密钥校验作为常规做法。

## 6. 使用 deploy-reinstall-dd（低于约 1 GiB）

先通过 SSH 和 `lsblk` 找出目标整盘，再将准确设备传入 Make 目标。用户常用形式：

```sh
make deploy-reinstall-dd \
  host=<hostname> \
  target-host=root@<hostname>.dora.im \
  device=/dev/vda
```

如果目标磁盘显示为 `/dev/sda`、NVMe 设备或其他名称，按实测结果替换 `/dev/vda`。命令里的 `device` 必须是整盘设备，不要写成分区路径。用户名、端口按实际 SSH 配置提供，例如：

```sh
make deploy-reinstall-dd \
  host=<hostname> \
  target-host=root@<ip-or-dns> \
  device=<verified-whole-disk> \
  port=<current-ssh-port> \
  identity_file="$HOME/.ssh/id_ed25519"
```

该脚本先把目标切换到 Alpine Live，再在本机准备/构建镜像并经 SSH 流式解压到远端执行 `dd`，最后重启进入 NixOS。即使 `dd` 过程不需要目标端有 Nix 或下载能力，目标仍必须能 SSH 连通。脚本可能长时间等待 Alpine SSH；只在确认它确实进入对应阶段后等待，不要并发启动第二次重装。

用户提供的简写命令 `make deploy-reinstall-dd host=${hostname} target-host=root@${hostname}.dora.im device=/dev/{sdax vda, xxx}` 中的大括号是设备选择占位，不可原样执行；应先通过 `lsblk` 确认并替换成唯一实际设备。

`password=` 参数可能进入进程参数或 shell history。优先使用公钥；不要将明文密码写入命令、文档或日志。如果脚本必须使用密码，应由用户提供安全交互方式，并检查脚本实际如何处理该值。

`dd` 方法同样会覆盖整盘。`dd_only=on` 仅适用于目标已经处于脚本要求的 Alpine Live 阶段，不能用来绕过前置检查。

## 7. 首次启动、SOPS 与服务验证

安装重启后使用部署端明确的 SSH 端口登录。先确认系统、身份和网络：

```sh
hostnamectl --static
cat /etc/os-release
readlink -f /run/current-system
ip -br address
ip route
lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS
```

确认 SOPS key 已落到持久化路径，并修正远端权限：

```sh
stat -c '%a %U:%G %s bytes' /persist/var/lib/sops-nix/key
chown root:root /persist/var/lib/sops-nix/key
chmod 0600 /persist/var/lib/sops-nix/key
```

不要读取或输出 key 内容。然后重新运行失败的 SOPS 安装单元：

```sh
systemctl reset-failed sops-install-secrets.service
systemctl restart sops-install-secrets.service
systemctl is-active sops-install-secrets.service
journalctl -u sops-install-secrets.service -b --no-pager
```

若服务仍失败，先读错误日志判断是 keyfile 路径/权限、age identity 不匹配、缺少加密文件还是 YAML/key 路径问题。不要通过关闭 SOPS、禁用服务依赖或把明文 secret 写进 Nix 配置来绕过。

SOPS 安装成功后检查失败服务：

```sh
systemctl is-system-running
systemctl --failed --no-pager
```

如果密钥依赖服务在 SOPS 失败期间已启动失败或读取了空文件，重启这些具体服务。先检查对应 NixOS 模块的 `sops.secrets.*.restartUnits` 和 systemd 单元名称；只重启本机确实依赖这些密钥的服务，不要盲目重启所有服务。DN42 主机还应核对接口、BIRD 和对等连接；不得读取/打印 WireGuard 私钥或 `wg showconf` 输出。

完成后确认 `systemctl is-system-running` 不再因 SOPS 报错而处于 `degraded`，SSH、DNS/网络及所需的密钥依赖服务正常，并检查本机 key 临时 staging 目录已删除。运行时状态检查不等于端到端业务验收；仍需按该主机承载的服务做对应连通性测试。

## 常见故障与恢复

- `Did you mean ...` 且找不到新主机：检查 `flake/hosts.nix` 的注册名是否精确匹配，确认 host directory 存在；Git flake 不包含未跟踪文件，使用 `path:` URI 或先由用户提交/纳入源代码。
- Terraform 数据没有新主机：不要手改 `lib/data/data.json`。让 Terraform 完成正确 hostname 的部署并运行仓库输出提取流程，再重新求值。
- kexec 后连接 `22222` 失败：安装器可能改为监听 22。核对 `--post-kexec-ssh-port`、防火墙/ACL 和实际监听端口。
- 属性或闭包错误发生在 disko 之前：不要重分区。修复源配置后从已启动的 installer 使用 `--phases disko,install,reboot`，并再次确认磁盘。
- 远端重启后 SOPS service 失败且日志报 keyfile 不存在：将本机 key 安全复制到 `/persist/var/lib/sops-nix/key`，设为 root:root、`0600`，重启 `sops-install-secrets.service`，再按实际失败列表恢复依赖服务。
- known_hosts 报 host key 改变：只有确认这是本次计划内重装的目标后，才核实并更新该单独 host/port 的记录；不要用全局关闭校验掩盖身份变化。

## 本次执行记录

- `sjc1`：`107.148.211.96:22222`，x86_64 QEMU/KVM UEFI，2 vCPU，约 1945 MiB RAM，50 GiB `/dev/vda`；公网 `ens7` 为 `107.148.211.96/25`、网关 `107.148.211.126`，内网 `ens8` 为 `10.91.42.3/23`。
- `sjc2`：`204.202.1.141:22222`，x86_64 QEMU/KVM UEFI，1 vCPU，约 961 MiB RAM，50 GiB `/dev/vda`；公网 `ens7` 为 `204.202.1.141/24`、网关 `204.202.1.254`，内网 `ens8` 为 `10.91.42.2/23`。实测按低于 1 GiB 选择 dd 安装方式。
- `sjc1` 使用 `nixos-anywhere` 安装成功，NixOS、静态网络和 SSH 正常。首次启动因未复制本机 SOPS key，`sops-install-secrets.service` 失败。
- 本机 `/var/lib/sops-nix/key` 已收紧到 `0600`，通过 SSH stdin 复制到 `sjc1:/persist/var/lib/sops-nix/key`；重启 SOPS 单元后系统从 `degraded` 恢复为 `running`，失败单元清零。
- Home Manager 启动日志显示用户 systemd 不可用时跳过用户 SOPS activation，因此 `.ssh/id_ed25519` 仍未生成。系统级 SOPS 已解密出 `/run/secrets/ssh/id_ed25519`；已将该文件安装到 `/home/tippy/.ssh/id_ed25519`，属主 `tippy:users`、权限 `0400`，并验证私钥与 `id_ed25519.pub` 的指纹一致。NixOS 系统用户模块已改为由系统级 SOPS 直接管理这个 home 路径，Home Manager 不再重复声明该 secret。
- `sjc2` 曾进入 kexec installer，但当时 flake/Terraform 注册仍是 `iad0`，因此在 disko 前因找不到 `sjc2` 配置而停止。远端原有 50 GiB `/dev/vda` 分区仍在，尚未被该次失败操作覆盖。
- 新注册名已在 `flake/hosts.nix` 和 `terraform/hosts.tf` 修正为 `sjc2`。安装前必须再次确认 Terraform 生成数据中有 `sjc1`、`sjc2`；当前工作区检查时 `lib/data/data.json` 尚无这两项，不能以缺失的 DN42 索引继续安装。
- Terraform 随后完成并生成 `sjc1=17`、`sjc2=18`，本机求值确认 DN42 地址正确。SJC2 第二次安装尝试使用 `--phases disko,install,reboot` 和 `--extra-files` 注入 SOPS key；传输期间报 `unexpected end-of-file`，之后 SSH `22` 超时、`22222` 拒绝连接。当前不能据此断定它是否已进入 disko；重新连接前先通过 SSH/控制台检查当前启动环境和 `/dev/vda` 分区，确认是否已格式化，禁止盲目重试。
- **2026-11-28 SJC2 完成记录**：重置后 SSH host key 改变，已只删除 `[204.202.1.141]:22222` 的旧 known_hosts 项并重新登记。确认主机 Debian 13、961 MiB RAM、1 vCPU、50 GiB `/dev/vda`、公网 `204.202.1.141/24`/网关 `204.202.1.254`、内网 `10.91.42.2/23`。按低于 1 GiB 分支运行 `scripts/deploy-reinstall-dd.sh`，先切到 Alpine 3.24，再将成功构建的 6 GiB `sjc2-disko-images/main.raw` 经 zstd/SSH 流式写入 `/dev/vda`，脚本报告 DD 完成、sync 和 reboot 完成。
- SJC2 首次 NixOS 启动后将本机 `/var/lib/sops-nix/key` 通过 SSH stdin 写到 `/persist/var/lib/sops-nix/key`，目标权限 `0600`；重启 `sops-install-secrets.service` 后状态 `active`。`/home/tippy/.ssh/id_ed25519` 与公钥指纹一致，目标权限 `0400`、属主 `tippy:users`。SOPS 加载后手动重启因启动时序失败的 `proxy-restart.service`，它重启 `sing-box.service` 成功；最终 `sing-box` 和 SOPS 服务均为 active，`systemctl is-system-running` 为 `running`，失败单元清零。
