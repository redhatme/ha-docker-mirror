# ha-docker-mirror

给 Home Assistant 用的 Docker 加速源切换脚本。一条命令装好，之后随时一键切换国内源 / 官方源，**不重启 docker、不断容器**。

适用：HAOS（含冬瓜版）、Debian/Armbian 上的 Supervised 或纯 Docker 部署。

## 一键安装

```bash
curl -fsSL https://raw.githubusercontent.com/redhatme/ha-docker-mirror/main/install.sh | sh
```

装完自动切到国内源。想换其它模式：

```bash
# 先测速，自动挑最快的三个
curl -fsSL https://raw.githubusercontent.com/redhatme/ha-docker-mirror/main/install.sh | sh -s -- auto

# 备用源
curl -fsSL https://raw.githubusercontent.com/redhatme/ha-docker-mirror/main/install.sh | sh -s -- cn2

# 恢复直连官方
curl -fsSL https://raw.githubusercontent.com/redhatme/ha-docker-mirror/main/install.sh | sh -s -- global

# 卸载
curl -fsSL https://raw.githubusercontent.com/redhatme/ha-docker-mirror/main/install.sh | sh -s -- uninstall
```

HAOS 上要先进 root 环境：网页终端 / SSH → `login`，或者 `ha > login`。

## 日常使用

| 命令 | 作用 |
|---|---|
| `docker-mirror` | 交互菜单 |
| `docker-mirror status` | 看当前用的源、是否生效、开机钩子在不在 |
| `docker-mirror cn` | 国内源（推荐） |
| `docker-mirror cn2` | 备用国内源 |
| `docker-mirror global` | 清空镜像，直连官方 |
| `docker-mirror test` | 测每个源的状态和延迟 |
| `docker-mirror auto` | 测速自动选最快 3 个 |
| `docker-mirror set URL [URL..]` | 用自定义源 |
| `docker-mirror onboot` / `offboot` | 装/卸开机自动恢复（只有 HAOS 需要） |

HAOS 上路径是 `/mnt/data/docker-mirror/docker-mirror.sh`，直接跑全路径即可；Debian 上装到了 `/usr/local/bin/docker-mirror`，全局可用。

## 原理（三句话）

1. **HAOS 根分区是只读 erofs**，改不了 `/etc/docker/daemon.json`。脚本把真实配置放到持久分区 `/mnt/data/docker-mirror/daemon.json`，再用 `bind mount` 盖到 `/etc/docker/daemon.json` 上。Debian 类系统根分区可写，直接改文件，不需要这一步。
2. **生效靠 `kill -HUP dockerd` 热重载**，不是 `systemctl restart docker`——后者会把 supervisor、HA core、加载项全杀掉。
3. **开机恢复靠 udev**（HAOS 上 `/etc/udev/rules.d` 是少数可写目录），`60-docker-mirror.rules` 触发 `systemd-run` 跑 `apply-boot.sh`，日志在 `/mnt/data/docker-mirror/boot.log`。

写盘前会用 `dockerd --validate` 校验一遍，JSON 不合法就不动原配置；原配置备份在 `daemon.json.orig` / `daemon.json.wb-orig`。

## 效率提示

- `registry-mirrors` **只对 `docker.io` 生效**。`ghcr.io`、`lscr.io`、`quay.io` 不走镜像——HA Core 和绝大多数加载项的镜像都在 ghcr.io，这个脚本对它们没有加速作用（实测 152 上 ghcr 直连约 4.5MB/s，docker.io 走镜像是 20MB/s）。
- 源不是越多越好：每个源都要试一次，挂掉的源会白等超时。**2~3 个足够**，最快的放第一个。
- 镜像只用于 pull，push 永远走官方，且需要登录。
- 换 HA Core 版本前可以先手动 `docker pull` 目标版本预热，之后 UI 里点更新就是秒切。

## 实测（192.168.5.152 / HAOS 18.4）

| 场景 | 结果 |
|---|---|
| `docker.m.daocloud.io` | 0.13s |
| `docker.1ms.run` | 0.23s |
| `docker.xuanyuan.me` | 1.76s |
| `docker.1panel.live` | 1.45s |
| 拉 `nginx:alpine`（19MB） | 1 秒 |
| 拉 `alpine:3.20` | 2 秒内 |
