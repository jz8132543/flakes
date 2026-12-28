# arx8 本地 AI

## 当前架构

- Strata 使用锁定 NUR 的 `pkgs.nur.repos.xddxdd.strata`，当前包版本为 `strata-runtime-0.2.13.1`，并使用该包配套引擎。
- 模型与运行配置位于 `/mnt/games/AI/strata`，权重不写入 Nix store。配置目录为 `xdg-data/strata`，启动入口为上游生成的 `run-iq3_xxs.sh`。
- Strata API 监听 `127.0.0.1:11437`；llama-swap 监听 `127.0.0.1:8080`，目前仅登记 `llama-cpp`。
- Open WebUI 已从 NixOS 配置移除：不再构建或启动 WebUI，也不再配置其 secret template、Traefik 路由或 Homepage 卡片。Strata、llama-swap 和模型 API 保留。
- Ollama API 服务（若主机导入对应模块）与本地推理服务独立保留，不再附带 Open WebUI 前端。

## 部署与日常检查

从仓库根目录部署 arx8：

```sh
nixos-rebuild switch --sudo --flake .#arx8 --keep-going
systemctl status strata llama-swap --no-pager
curl --noproxy '*' http://127.0.0.1:11437/v1/models
curl --noproxy '*' http://127.0.0.1:8080/v1/models
```

Strata 尚未声明 `wantedBy`，当前是手动启动的前台 systemd 服务。准备服务会生成运行文件，启动时可能下载缺失资源；排查前应先检查磁盘空间和内存：

```sh
df -h /mnt/games
free -h
systemctl status strata-model-prepare --no-pager
sudo systemctl start strata
sudo systemctl stop strata
nvidia-smi
```

若需要重新准备，使用声明的 `strata-model-prepare.service`，不要手工替换引擎或删除已下载权重。包版本与计划参考的 v0.2.17 CLI 不同，不能直接照抄 `strata launch` 参数；先核对当前 `strata --help` 与服务参数。开机准备、自动启动、lazy 与 idle unload 的完整生命周期仍需另行完成验收。

## 资源与验收边界

- 本机 RTX 4060 Laptop 总显存约 8 GiB。历史运行快照曾观察到 GPU 总占用 7287 MiB、Strata 服务约 6.9 GiB RSS；这些不是推理峰值或可用内存保证。
- mmap 专家模式依赖操作系统文件缓存和磁盘回读。原 IQ3_XXS 的官方 RAM+VRAM 估算约 47 GB；48 GB 主机不能据此保证完全 RAM 驻留，swap 不等于物理内存。
- llama-swap 的 600 秒 TTL 仅作用于 `llama-cpp`，不控制独立 Strata。两个大型模型并发加载的安全互斥尚未实现，不能同时加载两者。
- 本次移除只停用 WebUI 软件和入口，不删除任何已有服务数据目录或 SOPS 加密内容。

## DuET

DuET 是独立 PyTorch 钢琴转谱流程，不是 GGUF/llama.cpp 聊天模型；MIDI 可直接转谱，音频先经 Transkun 转 MIDI，再输出 MusicXML/MIDI。Wayne42/DuET 权重采用 CC BY-NC 4.0，商业使用受限。
