#!/bin/sh
# =============================================================================
#  ha-docker-mirror 一键安装（在线执行）
#
#    curl -fsSL https://raw.githubusercontent.com/redhatme/ha-docker-mirror/main/install.sh | sh
#
#  国内访问 GitHub 不稳时用这个（代理 raw）：
#    curl -fsSL https://gh-proxy.com/https://raw.githubusercontent.com/redhatme/ha-docker-mirror/main/install.sh | sh
#
#  参数（接在 sh -s -- 后面）：
#    cn        国内源（默认）
#    cn2       备用国内源
#    auto      先测速再自动选最快的三个
#    global    清空镜像源，直连官方
#    uninstall 卸载（恢复原配置、去掉开机钩子）
#
#  例：
#    curl -fsSL .../install.sh | sh -s -- auto
#    curl -fsSL .../install.sh | sh -s -- uninstall
# =============================================================================

set -u
VER=1.1
# 下载 docker-mirror.sh 的候选地址，按顺序试
BASES=${DM_BASE:-"https://raw.githubusercontent.com/redhatme/ha-docker-mirror/main https://gh-proxy.com/https://raw.githubusercontent.com/redhatme/ha-docker-mirror/main https://cdn.jsdelivr.net/gh/redhatme/ha-docker-mirror@main"}
ACTION=${1:-cn}

c_g="\033[32m"; c_r="\033[31m"; c_y="\033[33m"; c_b="\033[36m"; c_d="\033[90m"; c_n="\033[0m"
ok()   { printf "  ${c_g}✓${c_n} %s\n" "$*"; }
bad()  { printf "  ${c_r}✗${c_n} %s\n" "$*"; }
info() { printf "  ${c_b}·${c_n} %s\n" "$*"; }
dim()  { printf "  ${c_d}%s${c_n}\n" "$*"; }
die()  { bad "$*"; exit 1; }

printf "\n${c_b}HA Docker 加速源安装器 v$VER${c_n}\n"

# ---------- 检查 ----------
[ "$(id -u)" = "0" ] || die "要用 root 跑（HAOS 先 login，Debian 用 sudo -i）"

if command -v docker >/dev/null 2>&1; then
    info "docker: $(docker version --format '{{.Server.Version}}' 2>/dev/null || echo 未知)"
else
    die "没找到 docker，这不是 Home Assistant 机器？"
fi

# ---------- 判断环境：根分区可写 / 只读 ----------
mkdir -p /etc/docker 2>/dev/null
if touch /etc/docker/.wbprobe 2>/dev/null; then
    rm -f /etc/docker/.wbprobe
    MODE=direct
    DIR=/usr/local/bin
    TARGET=$DIR/docker-mirror
    info "环境：可写根分区（Debian / Armbian / Supervised）"
else
    MODE=bind
    DIR=/mnt/data/docker-mirror
    TARGET=$DIR/docker-mirror.sh
    info "环境：只读根分区（HAOS），用 bind mount 方案"
fi

# ---------- 卸载 ----------
if [ "$ACTION" = "uninstall" ]; then
    [ -x "$TARGET" ] || die "没装过（找不到 $TARGET）"
    "$TARGET" offboot
    "$TARGET" global
    info "已恢复直连官方"
    exit 0
fi

# ---------- 下载主脚本 ----------
mkdir -p "$DIR"
TMP=/tmp/.dm-install.$$
got=0
for b in $BASES; do
    URL="$b/docker-mirror.sh"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 8 -m 60 "$URL" -o "$TMP" && got=1 && break
    elif command -v wget >/dev/null 2>&1; then
        wget -q -T 10 -O "$TMP" "$URL" && got=1 && break
    else
        die "没有 curl 也没有 wget"
    fi
    dim "下载失败，换下一个地址：$URL"
done
[ "$got" = "1" ] || die "所有下载地址都不通，检查网络"

head -1 "$TMP" | grep -q '^#!' || die "下载到的不是脚本（可能被劫持或地址失效）"
sh -n "$TMP" || die "脚本语法检查失败，下载内容不完整"
cat "$TMP" > "$TARGET"
chmod 755 "$TARGET"
rm -f "$TMP"
ok "已安装到 $TARGET"

# ---------- 执行 ----------
echo
"$TARGET" install "$ACTION" || die "配置失败，原配置未改动"

# ---------- 收尾 ----------
echo
ok "安装完成，之后随时可以这样用："
if [ "$MODE" = direct ]; then
    dim "  docker-mirror status      看状态"
    dim "  docker-mirror cn          切国内源"
    dim "  docker-mirror global      改回直连官方"
    dim "  docker-mirror              交互菜单"
else
    dim "  $TARGET status"
    dim "  $TARGET cn"
    dim "  $TARGET global"
    dim "  $TARGET                 交互菜单"
fi
echo
