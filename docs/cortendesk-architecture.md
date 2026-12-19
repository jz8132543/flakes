# CortenDesk 架构与迁移

本文对应 `.kilo/plans/1797150754271-cortendesk-fra0-cu-migration.md`，说明 fra0 控制面与 cu 中继的声明式实现和上线边界。2026-12-13 后续要求将新业务库改为 SQLite，不再采用计划中的 MariaDB 或数据库密码。**代码配置不等于已经部署或验收。** 本文不授权系统切换、服务重启、SOPS 修改、Terraform apply、提交或推送。

旧 lejianwen/forapi、API PostgreSQL 迁移与备份记录保留在 [旧部署档案](../nixos/modules/services/rustdesk-server/docs/DEPLOYMENT.md)。本次生产切换、备份和协议验收见下文的验证边界。

## 设计边界

| 节点                 | 新角色                                                   | 不运行的角色                 | 状态                                                                |
| -------------------- | -------------------------------------------------------- | ---------------------------- | ------------------------------------------------------------------- |
| fra0                 | CortenDesk console/API、独立 SQLite 业务库、外置 hbbs/ID | hbbr、第二中继               | console 数据在 `/var/lib/cortendesk`；hbbs 沿用 `/var/lib/rustdesk` |
| cu                   | 外置 hbbr、Traefik WSS relay 入口                        | console、API、hbbs、中心私钥 | hbbr 沿用 `/var/lib/rustdesk`；不复制 hbbs 注册库                   |
| 其他旧 RustDesk 主机 | 保留各自既有选择                                         | 不自动加入新中继池           | 不因新命名空间自动迁移                                              |

fra0 是唯一注册/控制中心，cu 是唯一配置的中继。没有隐藏的 fra0 hbbr，也没有跨节点自动主备。cu 故障影响中继新会话；fra0 故障影响登录与新协商。已有 P2P 是否继续依赖客户端和协议，不能承诺无缝故障迁移。cu 对不同地区的入站可达性不保证一致，中心到中继探测不能代表两端实际网络。

```mermaid
flowchart TB
  N[原生控制端与被控端] -->|HTTPS 443 登录与策略| F[fra0 Traefik]
  F -->|loopback HTTP 21114| A[CortenDesk console/API]
  A -->|本地文件| D[(SQLite /data/database.sqlite)]
  N -->|WSS 443 /ws/id| F
  I -->|受保护的本机策略 API| A
  B[浏览器] -->|HTTPS/WSS 443| F
  F -->|/ws/id 到本机 WS 21118| I[fra0 hbbs]
  N -->|WSS 50569 /ws/relay| C
  P[对端] -->|WSS 50569 /ws/relay| C
  B -->|WSS 50569 /ws/relay| C[cu Traefik https-alt]
  C -->|本机 WS 21119| R[cu hbbr]
```

TURN 暂缓，图中不画成已可用路径。STUN 不承载媒体，不代表视频经 B 站转发，也不保证流量被识别为视频。

## 版本与实现

| 组件                  | 固定基线                                                                                                |
| --------------------- | ------------------------------------------------------------------------------------------------------- |
| Console               | `ghcr.io/marcpope/cortendesk`，release `1.24.0`，源码 commit `af723febbcdd113a7acddb1f2b00c2bce16ecd83` |
| OCI 多架构 index      | `sha256:299554001668ecff9eb862bc5fe7b26308da3a56fbddbadd74603ce68a625dce`                               |
| 实际 amd64 manifest   | `sha256:e572297caf3a75f0e6dffdfb069cf232a4fc67467666ef7f7b85de78fbb69fa1`                               |
| Server                | `marcpope/cortendesk-server` release `1.5.1`，官方静态 musl amd64 二进制                                |
| Server release 包哈希 | `sha256-W4gJHFUIz3KYnUITVcfAxgiRSmT8y8Pq3BMPbFtcgBI=`                                                   |

两个 OCI digest 含义不同，不能互相替代后仍称为同一个 manifest；检查运行架构时同时核对 index 和 amd64 对象。版本通过受控变更更新，不使用浮动 `latest`、不可控自动升级或 2.0 beta。当前本地 server 包仅声明 `x86_64-linux`，不是已支持任意架构的源码构建。

| 文件                                                  | 责任                                                                    |
| ----------------------------------------------------- | ----------------------------------------------------------------------- |
| `nixos/modules/services/cortendesk/settings.nix`      | 共享端点、server package、两条 STUN、OIDC 参数                          |
| `central.nix`                                         | fra0 OCI、SQLite、运行时凭据准备、bootstrap 和 console 入口             |
| `signal.nix`                                          | fra0 hbbs、凭据、策略就绪依赖、信令端口及 `/ws/id`                      |
| `relay.nix`                                           | cu hbbr、公钥凭据、后端隔离、WSS 路由及代理信任边界                     |
| `oidc.nix`、`scripts/keycloak-client.py`              | 仅安装管理员显式执行的 Keycloak reconcile CLI                           |
| `scripts/identity.py`                                 | 复用旧 `rustdesk-server/runtime.py` 身份转换，并在 hbbs exec 前预取策略 |
| `scripts/console-runtime.py`、`scripts/bootstrap.php` | 运行时秘密序列化、固定应用版本的幂等设置适配                            |
| `scripts/generate-secrets.py`                         | 手动生成初始 APP_KEY/server secret 到私有运行时文件，不修改 SOPS        |
| `pkgs/cortendesk-server/default.nix`                  | 固定 Server 发布包及其完整性                                            |

按角色显式导入模块；不添加空 `turn.nix` 或重复 enable 开关。新命名空间沿用仓库 rake 发现方式，不用 `default.nix` 把所有角色一起启用。旧集群入口不能和新实现同时启用、抢占相同端口。

### 运行与数据

console 使用仓库现有 OCI backend，容器服务名从 backend 推导，不固定假设 Docker 或 Podman。采用 host 网络且关闭 `CORTENDESK_EMBEDDED_SERVER`，不再 publish host 网络端口，也不运行镜像内置 hbbr。宿主原生 `rustdesk-signal.service`、`rustdesk-relay.service` 保留 Nixpkgs 编排的非特权身份和状态目录。

SQLite 使用容器 `/data/database.sqlite`，对应宿主 `/var/lib/cortendesk/database.sqlite`，由官方 entrypoint 创建并交给镜像的 www-data 访问。无需数据库用户或密码，不挂载 MySQL socket、不创建专用 MariaDB 库或账号，也不改变其他数据库服务的认证。console 持久目录与 hbbs 私钥目录分离，console 不挂载中心私钥，也不递归 chown hbbs 状态。现有全局 `/var/lib` 持久化覆盖这些目录，不重复挂载子目录。

新业务库不导入旧 API 用户、地址簿或审计。旧 PostgreSQL `rustdesk` 数据及 `/var/lib/rustdesk-api` 历史备份应保留，不能因切断旧服务而删库；卸载旧声明也不等于保留了可恢复备份。首次新库只初始化本地管理员 `i`，密码沿用 SOPS，既有运行期用户不由 bootstrap 批量删除。

### 初始化与拒绝启动

启动依赖是凭据准备 → console 容器创建 SQLite、迁移与 live health → `cortendesk-bootstrap.service` → `rustdesk-signal.service`。bootstrap 不依赖 hbbs，避免循环；容器重建或重启需重新执行 bounded health 与配置 reconcile。迁移、server-link、账号或设置错误必须失败退出，不能等待超时后继续。

这一门禁保护 hbbs 的初次监听，**不等于给所有 console/API HTTP 请求加了 readiness 认证门禁**：容器可能已对 Traefik 提供 HTTP，而 bootstrap 尚未成功。首次上线和故障恢复必须由获准运维通过既有受控入口/维护窗口限制公众访问，确认初始化成功后再交付业务；不能把容器 active 或 `/health/live` 单独当作可公开上线的批准。

版本绑定的 Laravel adapter 使用 User/Hash/Setting/Crypt/事务，不直接改 OIDC 密文列。只有密码哈希与 SOPS 不符才更新，撤销相应 token/session 等访问凭据，不每次重启重置用户 ID、2FA 或 issuer/sub 绑定。数据库 session driver 用于支持按用户撤销会话。APP_KEY 必须稳定保存；旧密文解密失败是故障，不是可静默覆盖的旧格式。

撤销有上游边界：已签发的无状态 HMAC Web ticket 最长存活12小时，share ticket 最长5分钟；它们不随数据库会话删除立即失效。管理员密码轮换撤销数据库/client/API 凭据，不等于立即撤销所有已签发 ticket 或已建立连接。紧急票据失效需要另行协调轮换 `server_secret`，并评估所有会话影响；本次不打源码补丁改变该协议。

策略固定 `approved`、`require_device_approval=1`、`auto_approve_signed_in=1`、`server_ip_match=0`。设备只有先登录已存在的 CortenDesk 用户并完成身份绑定时才自动批准；未登录或陌生设备仍保持 pending。不通过相同 NAT 出口 IP 猜 initiator 身份。

上游 hbbs 在首次没有策略时存在 fail-open 行为，因此不能仅声明 approved 设置就宣布安全。这里的无源码补丁封装在 **hbbs 绑定监听端口之前**，通过受保护的 `127.0.0.1:21114/api/server/policy` 拉取并校验 approved、`ip_match=false` 及设备/token 列表，原子写入 `/var/lib/rustdesk/policy_snapshot.json` 后才 exec hbbs。初次拉取失败必须拒绝绑定，不能用“以后会刷新”代替门禁。bootstrap 失败同样阻止 hbbs 启动。

运行后的定期刷新和缓存失联行为仍属于上游策略实现，不声称永久 fail-closed；控制面不可用时缓存可能陈旧，不能承诺即时撤销。恢复时不得删除身份或快照绕过检查。hbbr 不独立执行设备审批：公钥可公开，改造客户端绕过 hbbs 自行配对的风险仍在，不能承诺完全杜绝盗用中继。

## 入口与代理

| 节点     | 公网入口                                | 内部目标及保护                                                               |
| -------- | --------------------------------------- | ---------------------------------------------------------------------------- |
| fra0     | TCP 443，`rustdesk.dora.im`             | Traefik `https`；`/ws/id` 精确到 WS 21118，console/API 到 HTTP 21114         |
| cu       | TCP 50569，`cu.dora.im/ws/relay`        | Traefik 仅 `https-alt`，保留 path，到 `127.0.0.1:21119`                      |
| 两端内部 | console 21114、FPM 9000、WS 21118/21119 | 对各自不应公开的端口施加所属服务 nft guard，不能只依赖未列入 allowedTCPPorts |

fra0 拒绝非回环的 TCP 21115、21116、21118 和 UDP 21116。cu 拒绝非回环的 TCP 21117、21119，已撤销 50566 转发及 TCP/UDP 放行。TLS 在两端各自的 Traefik 终止，回环后端使用 HTTP/WS。网络运营方仍可观察目的 IP、连接时间和流量大小，也可能看到 DNS 和 TLS 握手中的主机名。

仅真实本机 loopback 代理在 hbbs/hbbr 和相关 Traefik entrypoint 信任列表中，关闭对应 `forwardedHeaders.insecure` 与 `proxyProtocol.insecure`。不信任公网 XFF/PROXY，也不粗放信任整个容器私网。共享 Traefik 的其他站点和有限握手/read 防慢请求能力不应被全局关闭。fra0 不透明反代 `/ws/relay` 到 cu，不把媒体跨国回流控制面；cu 不承载 API 或 `/ws/id`。

限速按 Server 1.5.1 的 `1024² bit/s` 单位理解：单会话与长期降级值 `128`，约 134.22 Mbps；`TOTAL_BANDWIDTH=572.20458984375` 对应十进制 600,000,000 bit/s。应用预算不是链路预留，更不保证多业务同时满速。

## SOPS 与身份

所有值由用户通过 `sops secrets/common.yaml` 编辑。下列是**解密后的层级结构**，不是要写入明文 Git 文件的示例值；斜杠路径表示二级映射，不是顶层带斜杠的 YAML 键。

```yaml
password: "<沿用现有管理员密码字段，不复制成第二份>"
cortendesk:
  server_private_key: |-
    <现有完整 Ed25519 PEM 私钥，包含原 BEGIN/END 行>
  server_public_key: "<现有匹配的完整 ssh-ed25519 公钥行>"
  app_key: "base64:<32 字节随机值的 base64 编码>"
  server_secret: "<新生成且中心两端一致的独立随机 secret>"
  oidc_client_secret: "<新生成且与 Keycloak client 一致的独立随机 secret>"
```

公私钥统一保存在 `cortendesk/server_private_key`、`cortendesk/server_public_key`，不再读取 `rustdesk` 下的同名字段。迁移时由用户在 SOPS 编辑器中移动原来的配对值，再保存并重新加密；不生成新身份，不直接移动或复制 `ENC[...]` 密文（SOPS 校验绑定字段路径）。私钥保持稳定，公钥由它推导，因此服务迁移不改变客户端 Key。旧 `rustdesk/api_jwt_key` 仅旧 API 回滚可能需要，新服务不使用，应与旧配置的加密恢复材料一起保留。

其他路径为 `cortendesk/app_key`、`cortendesk/server_secret`、`cortendesk/oidc_client_secret`。SQLite 不需要 `cortendesk/db_secret`；若此前已添加该项，可由用户在 SOPS 编辑器中删除，代码不会自动删除密文。当前也不需要 `cortendesk/turn_secret`。不能用任意实际密码作为 YAML 键。

以下脚本自动生成合法的两个初始值：APP_KEY 是 `base64:` 加32随机字节的 base64，server_secret 是独立32随机字节的64位十六进制。输出只包含文件路径，值写入 `$XDG_RUNTIME_DIR` 下随机命名的0600 YAML文件，不覆盖既有文件、不自动编辑 SOPS。要求 `$XDG_RUNTIME_DIR` 是当前用户拥有的0700运行时目录；不要将其指向仓库、持久目录或共享目录。普通系统没有 Python 命令时，先通过本仓库锁定工具环境取得 Python。

```sh
nix shell --no-update-lock-file --inputs-from . nixpkgs#python3 -c python3 \
  nixos/modules/services/cortendesk/scripts/generate-secrets.py
sops secrets/common.yaml
```

在可信编辑器中打开脚本返回的文件，将这两项合并到 SOPS 现有 `cortendesk` 分组，保留 `oidc_client_secret` 等其他字段，保存加密结果后删除临时 YAML。OIDC client secret 仍需单独准备并与 Keycloak 保持一致。不要把明文文件提交到 Git或粘贴到聊天。脚本不在启动时运行：仅首次初始化生成 APP_KEY，已有 APP_KEY 不应替换，后续升级继续使用同值；轮换前必须设计应用密文重加密与恢复方案。不要重生成现有 RustDesk 身份或旧 JWT。

身份转换复用既有 PEM/OpenSSH 校验：libsodium 私钥必须是 seed32+匹配 public32 的 base64，不是任意 64 字节或 PEM 原文。fra0 hbbs 保留 `/var/lib/rustdesk/id_ed25519`、公钥和 `db_v2.sqlite3`；发现既有身份不一致、危险 `.env` 覆盖或符号链接应拒绝启动，不自动轮换。只有 fra0 hbbs 加载私钥；console 与 cu hbbr 仅加载相同公钥，hbbr 设置非空 `KEY`。客户端公钥可通过 `sudo rustdesk-server-key` 查询，它不是管理员密码或授权凭据。

systemd `LoadCredential` 和受限 `/run` 文件承载秘密，OCI 只读挂载准备好的运行时数据；秘密不写入 Nix 字符串、镜像构建、命令参数或调试 dump。主机 root 仍能查看运行期环境/文件，不声称对管理员保密。common.yaml 的 SOPS 接收者可解密整份文件，public-only **服务加载**并不等于共享文件的密码学主机隔离。

轮换管理员密码后按声明式生命周期重新 reconcile，并验收旧 token/session 失效；轮换 server_secret 必须协调 console 与 hbbs 的同值输入，重新通过初次策略预取门禁。OIDC secret 还需要下述管理员 CLI 更新 Keycloak。不得只改一端后关闭鉴权来恢复连接，APP_KEY 和设备身份不作为例行轮换项。

## Keycloak 接入

issuer 为 `https://sso.dora.im/realms/users`，client ID 为 `cortendesk`，confidential Authorization Code + PKCE S256，scopes 为 `openid email profile`。关闭 implicit、direct access grants、service account、device grant 和 CIBA。精确回调为：

```text
https://rustdesk.dora.im/login/oidc/callback
https://rustdesk.dora.im/login/oidc/client-callback
```

post-logout 为 `https://rustdesk.dora.im/login`，web origin 仅该 HTTPS origin，不使用 `/*`。新 SSO 用户 deny、default-admin=false、verified email 必需、本地登录保留。只凭同 username 不授管理员，不猜测邮箱。`services.cortendesk.oidc.adminEmail=null` 是有意保留的待验收状态：LDAP seed 里出现邮箱不等于实际 Keycloak 登录声明已经验证。确认真实 `email`/`email_verified`、issuer/sub 与本地 i 后，才配置可信邮箱并进行首次链接；已链接后保留 issuer/sub。

既有 realm 的 `realmFiles` 不会可靠更新已有 client，而且当前没有可复用的 Keycloak Admin API 配置凭据。因此不创建自动 reconcile 服务、不假设 bootstrap admin 仍有效、不借 LDAP/应用密码、不直接写 Keycloak SQL。安装的 `cortendesk-keycloak-reconcile` 仅供获准管理员显式运行。

管理员须先通过既有受支持的 Keycloak 管理登录流程取得短期 bearer token，授权在 users realm 查询/管理 client、读取 client secret 及查看 client scopes（标准角色如 `manage-clients`、`query-clients`、`view-clients`、`view-realm`，或等价的细粒度授权）；不要把普通用户 token 当管理 token。将**仅 token 字符串**写入 root 拥有、0600 的受限运行时文件，例如 `/run/private/cortendesk-admin-token`，不要通过命令行、shell history 或聊天传递。CLI 本身不取得 token、不创建用户、也不放宽 realm 权限。独立获准后运行：

```sh
sudo cortendesk-keycloak-reconcile --admin-token-file /run/private/cortendesk-admin-token
```

CLI 从 SOPS 运行时路径读取 `cortendesk/oidc_client_secret`，只通过支持的 HTTPS Admin REST API 幂等创建/更新该 client。完成后删除临时 token 文件并按管理流程失效 token；client secret 变更后须显式重跑 CLI。命令成功只证明配置 reconcile，不证明 console/原生 SSO 成功。必须测试两个登录入口均回到同一个 i、无额外注册用户，IdP 故障时本地密码仍能登录。上游 `CORTENDESK_OIDC_DISABLED` 可作应急恢复，但修改运行配置/重启仍需独立授权，不得通过禁用本地登录或开放注册掩盖问题。

## 客户端与传输

| 字段         | 内容                                                        |
| ------------ | ----------------------------------------------------------- |
| ID Server    | `rustdesk.dora.im`（默认补全 `:21116`，也可显式填写端口）   |
| API Server   | `https://rustdesk.dora.im`                                  |
| Relay Server | fork 内置 `wss://cu.dora.im:50569/ws/relay`，由底层直接使用 |
| Key          | 与现有服务相同的 base64 原始公钥，不填 OpenSSH 整行         |

Windows x64 与 Android ARM64 fork 默认开启 `allow-websocket`、`disable-udp`，关闭不安全的证书回退及 WebRTC、UDP、IPv6 打洞。双方都应使用新配置。已有用户设置优先，升级后需核对实际选项。不要清空设备身份及历史。hbbs 设置 `ALWAYS_USE_RELAY=Y`、`UDP_PUNCH=N`、`IPV6_PUNCH=N`。

更新检测、rdgen、`@public`/`@other-server` 等路径仍可能请求第三方服务。公网入口的 TLS 策略不覆盖任意第三方连接，也不能为独立 hbbr 增加账号鉴权。

策略的 `ice-servers` 与浏览器 `webclient_ice_servers` 保留以下列表。当前浏览器 WebRTC 关闭。

```text
stun:stun.chat.bilibili.com:3478,stun:stun.miwifi.com:3478
```

不静默替换为其他公共池；空列表可能恢复上游默认池，因此错误配置应拒绝而不是写空。公共 STUN 没有本项目 SLA，可能记录元数据，Binding response 与 selected pair 仍需真实端点验收。应从实际物理网卡/客户端验证，不能把代理 DNS 成功或 `nc -u` 当作 STUN 成功。

浏览器信令使用 `wss://rustdesk.dora.im/ws/id`，relay 使用 `wss://cu.dora.im:50569/ws/relay`。没有原生公网 TCP 回退。

RustDesk 1.5.5 的 Flutter 设置页用 `test_if_valid_server()` 校验 ID 和 Relay 的主机地址，`https://rustdesk.dora.im` 只填入 API Server。仅设置 HTTPS API 不会改变原生 ID 传输。启用 `allow-websocket` 后，`check_ws()` 根据 HTTPS API 为域名选择 WSS，ID 连接到 `wss://rustdesk.dora.im/ws/id`，与 API 共用 443。Traefik 在此终止 TLS，按路径转给 hbbs。验收需要看到 WebSocket 升级成功并验证注册和心跳。

**官方原生客户端的设置页无法分别指定两个 WSS 端口。** 1.5.5 默认将 hbbs 下发的 `cu.dora.im:50569` 转成 `wss://cu.dora.im/ws/relay`，实际使用 443。fork 在被控端预设完整 WSS 地址，`check_port()` 和 `check_ws()` 均保留原值。控制端使用协商结果。不要设置全局 `websocket-port`，否则 ID 也会改用该端口。官方设置页可能拒绝重新保存完整 WSS 地址。

1.5.0 的 `websocket.rs` 包含接受无效证书重试的路径。1.5.5 的 `tls.rs` 在 `allow-insecure-tls-fallback` 未开启时返回 `Some(false)`，默认拒绝无效证书。保持此选项关闭，验收时同时核对客户端实际配置和服务端身份。

### TURN 暂缓依据

只读盘点显示 cu `services.coturn.enable=false`；现有 LiveKit turn 与 turn-proxy 在 IPv6 GUA 的 UDP/TCP3480、TCP5351，以及 proxy 的 loopback5351 监听，relay 池为 64000–64499 与 64500–64999。它们不在 cu 供应商 IPv4 50560–50569 映射范围内。既有 discovery 的 turns443 声明不能证明 cu 的 50569 或 IPv4 allocation 可用。

UDP50560–50564 与 TCP50565 在盘点时没有监听，只是候选，不是已分配端口或供应商接受证明。未来方案可能用 UDP50560/TCP50565 作控制、UDP50561–50564 作小 relay 池，但还缺供应商逐端口确认、有效 external/relay 地址与真实 Allocate/Permission/ChannelBind/双向 payload/Refresh/释放、错误凭据及耗尽测试。四端口池容量有限，不能据此承诺规模。

因此当前不新增 `turn.nix`、TURN DNS、凭据或 ICE endpoint，不修改既有 LiveKit/Matrix/Talk 认证与池。后续获准启用也要保护 SSH TCP50560、Tailscale UDP50565、DN42 和现有 HTTPS/HTTP3；防火墙放行不会创建 NAT 映射。完整只读清单见 [cu PORTS](../nixos/hosts/cu/PORTS.md)。

## 升级与上线

以下是待授权执行的操作手册，不是执行记录。源码/SOPS/备份/测试门槛未满足时停在上线前。

1. 审阅 `git status`、整个目标系统 diff 和新模块 imports，确认没有同时启用旧集群，也没有顺带部署他人的 AI、Keycloak 或网络改动。新 untracked 文件须进入明确的 Git flake 源边界，不能用 `git add --all` 或 `--impure` 掩盖遗漏。
2. 用户补齐 SOPS 的 `cortendesk` 五项字段，公私钥沿用原 RustDesk 身份并迁入该分组，保留现有管理员密码及旧 API 的加密恢复材料。检查两节点解密权限与运行时文件权限，不打印 secret；禁止默认密码或临时裸 secret 启动。
3. 在切换前获得独立备份授权并制作一致性恢复材料：旧 PostgreSQL `rustdesk` custom-format dump；hbbs SQLite 在线 backup 或停写快照（正确处理 WAL/SHM）；原版本/系统代际、公钥指纹、nft/Traefik 配置；身份私钥只进入受限加密备份。目录0700、文件0600，验证可恢复性，不只确认文件存在。
4. 对新 console 的 `/var/lib/cortendesk`、SQLite 业务库及稳定 APP_KEY/相关 SOPS 版本建立配套恢复材料。使用 SQLite 在线 backup 或停写快照，正确处理 WAL/SHM，不能只复制正在写入的单个文件。旧 PostgreSQL backupAll 不会覆盖该库。
5. 完成焦点检查，涵盖真实同版本协议、approved 首绑门禁、身份拒绝覆盖、凭据序列化/轮换、nft original destination 与内网端口、OIDC 幂等和客户端 WS 转换。先通过访问控制/网络风险测试，再考虑生产切换。
6. 先切 cu，验证 50569 WSS 和管理链路，确认 50566 已释放。再切 fra0，验证 console、SQLite、bootstrap、hbbs、443 WSS 和原生端口隔离。禁止两个 hbbs 同时写同一注册库。
7. 对每台获准主机使用仓库受控部署流程执行必要的一次 build+switch；`nixos-rebuild switch` 自带构建，不再例行重复 full build。失败不能激活旧未验证 result 冒充新成功。不使用会附带 apply/commit 的 Terraform 包装器，本次无 DNS 变更。
8. 使用两台测试设备完成本地 i 登录、设备审批、原生 direct/relay 和浏览器 fallback，再逐台推广。取得短期管理 token 后显式执行 Keycloak reconcile，核实邮箱/issuer/sub 并分别验收浏览器与原生 SSO；在本地恢复登录验证前不关闭本地密码。

版本升级时核对 release 兼容矩阵、镜像 index/目标架构 digest、server release hash、许可及 migration；同步审查版本绑定的 PHP adapter、镜像 UID/entrypoint/socket 权限、环境变量和协议测试。先准备业务库/APP_KEY/持久目录一致备份，再在隔离环境验证；不能只更新镜像 tag 而保留不兼容 adapter，也不能为了绕过校验直接删版本检查。

## 回滚与恢复

1. 获准后先停止新服务写入，保存新 SQLite 业务库、console 数据和 hbbs 注册库的一致快照。保留新数据用于调查，不能反向导入旧 API schema。
2. 恢复已审阅的 fra0/cu 原服务选择、可执行包和端口规则，使旧 API 重新连接原 PostgreSQL `rustdesk`。旧库未删除且不导入新业务数据，因此不需重建旧账号，但仍需核对切换前后的真实状态。
3. hbbs 注册库曾被新版本写入时，先核对 schema/版本兼容；必要时恢复切换前完整一致快照及 sidecar 处理方案，并明确新设备可能需要重新注册。保留相同 Ed25519 身份，不能通过删密钥、清库或启动第二个 hbbs 解锁。
4. Nix 代际回滚不会自动回滚数据库、APP_KEY、SOPS 或 `/var/lib`。SQLite migration 可能不能降级，只有匹配版本和数据快照的恢复才是完整回滚。旧 SQLite→PostgreSQL 的历史回滚另见旧部署档案，不混用两次迁移步骤。
5. 恢复后重新验证登录、身份指纹、实际原生中继、管理链路与拒绝路径。短期 token 已清理，Keycloak client 是否保留/禁用按单独授权处理，不删除整个 realm 或修改其他 client。

## 验证边界

### 仅 TLS 公网入口

2026-12-15 切换 cu 第 117 代、fra0 第 386 代。隔离源码在修改前分别复现第 116 和 385 代，回滚这两代会重新暴露原生端口。cu 只重载 nftables。fra0 重载 nftables 并重启控制台和信令，`switch` 返回 4，仅报告第 385 代已有的三个无关故障。SQLite `quick_check` 通过，保留原设备审批策略。

两台主机的生效规则和 IPv4/IPv6 虚拟机测试确认后端端口隔离。公网 HTTPS 健康检查和登录页返回 200，未认证策略 API 返回 401。ID WSS 验证证书并通过 TLS 1.3 升级，完整 RustDesk `RegisterPk`、心跳及 NAT 请求通过；随后释放临时测试 ID，注册记录仍为 8。ID 返回 `TestNatResponse`，cu 的 50569 WSS 连接通过双向数据测试。单独发送通用 WebSocket Ping 会断开，不能据此判定远程桌面可用性。fra0 到 cu 公网 IPv4 超时，`cu.dora.im` 从 fra0 未解析到 AAAA。两端实际网络都必须能到达中继。

`cortendesk-network-test` 和 `cortendesk-client-ws-test` 在主工作区通过。主工作区缺少 `scripts/generate-secrets.py`，`cortendesk-cluster-test` 在临时副本恢复原脚本后通过。真机安装、登录、远控及长连接仍须单独验收。

### fra0 第 385 代

2026-12-15（fra0 本地时间）使用隔离构建切换至第 385 代。首次切换时 LDAP 同步早于本机 PostgreSQL 就绪，造成 Keycloak 启动失败。回滚至第 383 代并恢复登录后，增加 `After=postgresql-ready.target` 再次切换。Keycloak、OpenHands 登录代理和 LiveKit 五个服务均已运行（历史记录；LiveKit 后续已从配置退役）。第二次 `switch` 返回 4，报告的 `nextcloud-config-koofr`、`podman-mongodb` 和 `podman-save-restricted-content-bot` 在切换前已经失败或持续重启。

停写备份位于 fra0 的 `/var/lib/private/cortendesk-rollback-kzF4ez2d/backup.age`，仅 root 可读，解密依赖该机对应的 SSH Ed25519 主机私钥。已验证解包、身份文件一致性、两个 SQLite 库完整性和 `pg_restore` 完整解析。未做 PostgreSQL 实库恢复。旧 PostgreSQL 库保留，原 hbbs 注册库验收前后均为 8 条。隔离构建当时复用了 `contextforge/mcp_api_key`、`contextforge/secret_key`、`livekit/master_secret`、`memos/oidc_client_secret` 的生产基线密文。ContextForge 与 LiveKit 随后已从 NixOS 配置退役，其旧加密值不再是当前系统构建依赖；SOPS 密文由用户自行审查和清理。

公网 `/health/live` 和 `/login` 返回 200，未认证的 `/api/server/policy` 返回 401。SQLite 仅有管理员 `i`，策略为 `approved`，要求设备审批且禁用自动审批和 IP 匹配。`/ws/id` 经 TLS 1.3 升级为 WebSocket，返回有效 `TestNatResponse`。原生 21116 的两条独立连接均通过签名校验和加密往返。同一未注册连接连续两次请求时遇到断连，未验证注册后长连接。cu 的 TCP 50566 与 WSS 50569 混合配对通过 64、16384、65536 字节双向传输。测试使用协议程序，未写入测试设备。

OIDC 登录入口以授权码和 PKCE S256 跳转到 `users` realm。现有 `cortendesk` 客户端允许 `https://rustdesk.dora.im/*`，仍启用了 implicit、direct grants 和 service accounts。未执行管理端 reconcile，`i` 未绑定已验证邮箱。真实登录、设备审批及双机画面、音频和输入仍待验收。

### 隔离测试

2026-12-13 实施验证使用 `/tmp/kilo/cortendesk-source` 显式临时源码快照，保留锁定输入，不暂存文件、不使用 `--impure`。两节点完整 system derivation 求值通过；未构建或激活生产系统。`cortendesk-cluster-test` 和 `cortendesk-client-ws-test` 构建通过，`cortendesk-network-test` 两台隔离 VM 数据面测试执行通过。没有运行生产备份或 UI 验收。

最终验证命令如下；生产部署不能直接把此临时快照当作已审阅的发布源。NixOS 与 Colmena 均发现相同角色：fra0 signal=true/relay=false，cu signal=false/relay=true，包版本1.5.1。

```sh
nix eval --no-update-lock-file --raw 'path:/tmp/kilo/cortendesk-source#nixosConfigurations.fra0.config.system.build.toplevel.drvPath'
nix eval --no-update-lock-file --raw 'path:/tmp/kilo/cortendesk-source#nixosConfigurations.cu.config.system.build.toplevel.drvPath'
nix build --no-update-lock-file --no-link --builders '' \
  'path:/tmp/kilo/cortendesk-source#checks.x86_64-linux.cortendesk-cluster-test' \
  'path:/tmp/kilo/cortendesk-source#checks.x86_64-linux.cortendesk-client-ws-test' \
  'path:/tmp/kilo/cortendesk-source#checks.x86_64-linux.cortendesk-network-test' -L
```

专项 check 包含4项原身份测试、8项新身份/策略门禁、14项 mocked Keycloak API、5项运行时凭据序列化/失败测试和 PHP 语法检查。真实 Server 1.5.1 覆盖 secure_tcp v1、UDP IPv4/IPv6 loopback、WS 注册/心跳、16组并发 WS 双向配对，以及从认证 HTTP 策略和离线缓存重启的 approved-only 拒绝/允许矩阵。Nix sandbox 只有 loopback，明确跳过 TCP↔WS 和完整 UDP/IPv6 punch；另外的非 loopback 本地 `--require-tcp-relay` 运行通过8组混合配对及完整信令测试，无 SKIP。它们不是实际跨网 P2P、WebRTC 媒体或 TLS/WSS 验收。

客户端检查从 1.5.0 及 1.5.5 固定源码提取原函数运行，分别通过 5 项和 7 项 URL 回归。1.5.5 覆盖 Relay 留空时的端口选择及 fork 预设的完整 WSS 地址。另有 5 项 STUN parser 离线测试。只读网络实测中，fra0/cu 均收到 B站和小米合法 Binding response。两域名未解析出 AAAA，未取得外部 IPv6 Binding 结果。arx8 两者超时，路由指向 Meta TUN/table2022，因此不能称物理网卡直出测试失败或成功。未更改代理和路由。

### Android WSS 网络就绪

2026-12-15 的手机排障检查确认：ID WSS 的 RustDesk 设备密钥注册、心跳和 NAT 请求均成功。服务端网络路径可用；如果 Android 显示 `not_ready_status`，高概率是客户端仍使用关闭的原生 21116，而不是 WSS。标准 Android 客户端需在设置中启用 `Use WebSocket`。CortenDesk 的控制连接仍要求 API 登录，设备审批策略不变。

cu 的公网 NAT 只映射 5056x。虽然主机可配置 443，但外部 TLS 探测失败，因此不能把标准 WSS 443 中继路由部署到 cu。官方 1.5.5 会把 hbbs 广告的 `cu.dora.im:50569` 规范化为默认 WSS `wss://cu.dora.im/ws/relay`，所以没有专用 relay URL 时会误连 cu:443。Dora fork 使用显式的 `wss://cu.dora.im:50569/ws/relay`，是本部署当前支持的客户端入口。

### 客户端 fork 构建

Fork 默认分支 `dora-defaults-1.5.5` 的提交 `d2ba43b4043a54afcc2db42027e38f9392f0f9d0` 已推送。Actions `49469042246` 成功发布 [dora-1.5.5-d2ba43b4043a](https://github.com/jz8132543/rustdesk/releases/tag/dora-1.5.5-d2ba43b4043a)，包含 Windows x64 EXE/MSI 和 Android ARM64 APK，并通过发布产物检查。APK 使用临时调试签名，不保证跨构建覆盖安装。

隔离的真实 Console 1.24.0/Laravel 13.45.0 fixture 完成 SQLite migrations、仅 i 初始化、重复执行不变、密码轮换撤销 token/session、保留2FA/OIDC/其他用户、非法空 ICE 拒绝，以及 Laravel Env 保留特殊字符测试。不替代生产 container 启动验收。源码阅读、mock、VM和只读网络盘点都不等于新系统已上线。

真实应用回归助手保存在 `tests/cortendesk-bootstrap-test.php`，仅允许显式 `CORTENDESK_DISPOSABLE_TEST=1` 和 SQLite；在隔离命名空间挂载固定应用及 disposable state 后运行，绝不可绑定生产库。普通专项 check 仅检查其 PHP 语法，真实应用 fixture 已另行执行，不把它冒充 sandbox 中执行了完整 OCI。

后续 SQLite 调整的 `cortendesk-cluster-test` 已再次通过：断言无需数据库 secret/socket/服务依赖，5项运行时凭据测试及3项密钥生成安全测试通过。生成测试只使用并删除临时测试值；未生成或安装生产凭据、修改 SOPS 或部署。

| 层次              | 可证明什么                                                   | 不能替代什么                       |
| ----------------- | ------------------------------------------------------------ | ---------------------------------- |
| 静态格式/源码审阅 | 模块与固定版本接口、结构和明显错误                           | Nix 求值、协议/运行时行为          |
| Nix 求值          | 两节点角色、选项、端口/路由/凭据声明可合并                   | 包构建、秘密实际存在、激活         |
| 包/协议检查       | 固定 server 的 secure_tcp、错误 key、WS/TCP 配对等测到的行为 | 真实公网网络、客户端画面与音频     |
| nft VM 检查       | 被测试规则的数据面、源地址、内部端口拒绝与管理端口保持       | 供应商 NAT、生产 Traefik、真实吞吐 |
| 系统构建          | 目标 closure 可构建                                          | 激活、登录、设备审批及 UI          |
| 部署与真机验收    | 实际版本、日志、UI、selected pair、流量联合证据              | 未测平台、并发边界和长期可靠性保证 |

待真机验收项目包括本地密码和 SSO、设备审批与拒绝、两端实际 WSS 路径、画面、音频、输入、30 分钟以上长连接及 Wi-Fi/蜂窝切换。确认 WSS 不可达时不会改走已关闭的原生入口。

平台硬件编解码、H.265/AV1/4:4:4、音频捕获、Android 权限、WebCodecs、终端/摄像头等仍受双方平台、编译与授权约束。Fork 基于官方 1.5.5 上游构建，尚未完成 Windows/Android 真机编解码、AV1、权限和控制/被控实测。没有默认开启无人值守、公开注册、永久分享或 beta Agent。临时分享应可撤销、有时限/并发约束和目标确认；上游 share viewer 不下发静态 TURN 凭据，不为此打补丁。

HTTPS/WSS、加密 DNS 和自建服务不会隐藏目标 IP、SNI、证书、包长、时序或 TLS 指纹；当前域名本身含 rustdesk。不降低证书校验或终端授权来追求“可用”，不承诺流量不可识别或100%保密。STUN 与 P2P 应按实际路由验证，不全局重写现有代理、防火墙或策略路由。

## 上游依据

- [Console v1.24.0](https://github.com/marcpope/cortendesk/releases/tag/v1.24.0) 与 [entrypoint](https://github.com/marcpope/cortendesk/blob/v1.24.0/docker/entrypoint.sh)。
- [Server v1.5.1 环境变量](https://github.com/marcpope/cortendesk-server/blob/v1.5.1/docs/environment-variables.md) 与 [策略实现](https://github.com/marcpope/cortendesk-server/blob/v1.5.1/src/policy.rs)。
- [WebRTC](https://github.com/marcpope/cortendesk/wiki/WebRTC-Connections)、[设备策略](https://github.com/marcpope/cortendesk/wiki/Strategies-%28Device-Policies%29)、[OIDC](https://github.com/marcpope/cortendesk/wiki/Single-Sign-On-%28OIDC%29)。
- [RustDesk 1.5.0 对应 check_ws](https://github.com/rustdesk/hbb_common/blob/229b904508364c8997aad0fb5af57effac859f60/src/websocket.rs) 与 [1.5.5 对应版本](https://github.com/rustdesk/hbb_common/blob/4aa4ed26519b15ede45ca3fa5b955c687b4cd3ae/src/websocket.rs)。

上游文档和固定源码用于说明接口，不代替本项目的构建、生产部署和客户端验收证据。
