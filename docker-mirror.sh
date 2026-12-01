#!/bin/sh
# =============================================================================
#  docker-mirror.sh  —  Docker 加速源切换器（HAOS / Debian / Supervised 通用）
#  version 1.1
#
#  两种运行环境，脚本自动识别：
#    · 只读根分区（HAOS）：写不进 /etc/docker/daemon.json，
#      改用 bind mount 把持久文件 /mnt/data/docker-mirror/daemon.json 盖上去，
#      开机由 udev 钩子自动恢复。
#    · 可写根分区（Debian / Armbian / Supervised）：直接改 /etc/docker/daemon.json。
#
#  统一用 kill -HUP dockerd 热重载 —— 不重启 docker、不断任何容器。
#
#  用法：
#    ./docker-mirror.sh                 交互菜单
#    ./docker-mirror.sh status          当前状态
#    ./docker-mirror.sh cn              国内源（推荐，实测最快三个）
#    ./docker-mirror.sh cn2             备用国内源
#    ./docker-mirror.sh global          清空镜像，直连官方
#    ./docker-mirror.sh test            测各个源
#    ./docker-mirror.sh auto            测速后自动选最快 3 个
#    ./docker-mirror.sh set URL [URL..] 自定义源
#    ./docker-mirror.sh onboot          装开机自动恢复（仅只读根分区需要）
#    ./docker-mirror.sh offboot         卸载开机自动恢复
#    ./docker-mirror.sh install [cn|cn2|global|auto]   一键装好（安装器调用这个）
# =============================================================================

VER=1.1
LIVE=/etc/docker/daemon.json
BASE=/mnt/data/docker-mirror          # 只读根分区时，持久文件放这儿
RULE=/etc/udev/rules.d/60-docker-mirror.rules

# ---- 判断 /etc/docker 能不能直接写 ----
mkdir -p /etc/docker 2>/dev/null
if touch /etc/docker/.wbprobe 2>/dev/null; then
    rm -f /etc/docker/.wbprobe
    MODE=direct
    SRC=$LIVE
    ORIG=$LIVE.wb-orig
    BOOTSH=
    LOG=/var/log/docker-mirror.log
else
    MODE=bind
    SRC=$BASE/daemon.json
    ORIG=$BASE/daemon.json.orig
    BOOTSH=$BASE/apply-boot.sh
    LOG=$BASE/boot.log
fi

# ---- 预设源（152 上实测延迟：daocloud 0.13s / 1ms 0.23s / 玄辕 1.7s）----
CN1="https://docker.m.daocloud.io https://docker.1ms.run https://docker.xuanyuan.me"
CN2="https://docker.1panel.live https://dockerproxy.net https://hub.rat.dev"
POOL="$CN1 $CN2"

R='\033[31m'; G='\033[32m'; Y='\033[33m'; B='\033[36m'; D='\033[90m'; N='\033[0m'
ok()   { printf "  ${G}✓${N} %s\n" "$*"; }
bad()  { printf "  ${R}✗${N} %s\n" "$*"; }
warn() { printf "  ${Y}!${N} %s\n" "$*"; }
dim()  { printf "  ${D}%s${N}\n" "$*"; }
title(){ printf "\n${B}%s${N}\n" "$*"; }
# 200/401/302/307 都算源可用（401 只是要临时 token，docker 会自动换）
is_ok() { case "$1" in 200|401|302|307) return 0 ;; esac; return 1; }

# ---------- 基础 ----------
prepare() {
    if [ "$MODE" = bind ]; then
        mkdir -p "$BASE"
        if [ ! -s "$SRC" ]; then
            cat "$LIVE" > "$SRC"        # 首次：把只读分区里的原配置抄一份当底稿
            [ -s "$ORIG" ] || cat "$LIVE" > "$ORIG"
        fi
    else
        [ -s "$ORIG" ] || cat "$LIVE" > "$ORIG" 2>/dev/null   # 留一份原配置备份
    fi
}

# 判断 bind 是否真的还在（inode 相同才算；用 sed -i / mv 会换 inode 从而失效）
mounted() {
    [ "$MODE" = direct ] && return 0
    [ "$(stat -c %i "$LIVE" 2>/dev/null)" = "$(stat -c %i "$SRC" 2>/dev/null)" ] \
        && [ -n "$(stat -c %i "$SRC" 2>/dev/null)" ]
}

mount_on() {
    [ "$MODE" = direct ] && return 0
    mounted && return 0
    umount "$LIVE" 2>/dev/null
    mount --bind "$SRC" "$LIVE" 2>/dev/null
    if mounted; then return 0; fi
    bad "bind mount 失败：$LIVE"
    return 1
}

# 就地写入。注意：绝对不能用 mv / sed -i，会换 inode 导致 bind mount 指向旧文件
write_in_place() { cat "$1" > "$SRC"; }

# dockerd 版本太老就没有 --validate，此时跳过校验
have_validate() {
    dockerd --validate --config-file=/dev/null 2>&1 | grep -qi "unknown flag" && return 1
    return 0
}

# render "url1 url2 ..."  →  生成合法 daemon.json
#   1) 去掉旧的 registry-mirrors 行
#   2) 顺手修掉「最后一个键后面的逗号」（JSON 里 } 前面有逗号是非法的）
#   3) 把新的一行插到 { 后面
render() {
    local list="$*" tmp=$SRC.tmp json="" s
    if [ -n "$list" ]; then
        for s in $list; do json="$json\"${s%/}\","; done
        json="[${json%,}]"
    fi
    awk -v ins="$json" '
        function emit() { if (ins == "") print "    \"registry-mirrors\": [],"; else print "    \"registry-mirrors\": " ins "," }
        /"registry-mirrors"/ { if ($0 !~ /\]/) skip = 1; next }
        skip { if ($0 ~ /\]/) skip = 0; next }
        { buf[++n] = $0 }
        END {
            for (i = n; i >= 1; i--) if (buf[i] ~ /[^[:space:]]/) { tail = i; break }
            for (i = tail - 1; i >= 1; i--) if (buf[i] ~ /[^[:space:]]/) { lastc = i; break }
            for (i = 1; i <= n; i++) {
                if (i == lastc) sub(/,[[:space:]]*$/, "", buf[i])
                print buf[i]
                if (!done && buf[i] ~ /\{/) { emit(); done = 1 }
            }
        }
    ' "$SRC" > "$tmp"
    if ! grep -q '"registry-mirrors"' "$tmp"; then
        bad "daemon.json 结构异常，找不到插入点，已放弃"
        rm -f "$tmp"; return 1
    fi
    if have_validate; then
        if ! dockerd --validate --config-file="$tmp" >/dev/null 2>&1; then
            bad "配置校验不通过，未改动（原配置保留）"
            rm -f "$tmp"; return 1
        fi
    fi
    write_in_place "$tmp"
    rm -f "$tmp"
}

reload_docker() {
    local pid
    pid=$(pidof dockerd 2>/dev/null)
    if [ -n "$pid" ]; then
        kill -HUP "$pid" 2>/dev/null || { bad "热重载失败"; return 1; }
    elif command -v systemctl >/dev/null 2>&1; then
        systemctl reload docker 2>/dev/null || { bad "热重载失败"; return 1; }
    else
        bad "找不到 dockerd"; return 1
    fi
    sleep 3
}

mirrors_now() {
    docker info 2>/dev/null | awk '
        /^ *Registry Mirrors:/ { f=1; next }
        f && /^ [A-Za-z]/ { exit }
        f && NF { print }
    '
}

verify() {
    local want cur
    want=$(grep -o 'https://[^"]*' "$SRC" 2>/dev/null | head -1)
    cur=$(mirrors_now)
    if [ -z "$want" ]; then
        if [ -z "$cur" ]; then ok "已清空镜像源：拉取直连 registry-1.docker.io"; else warn "没清干净"; echo "$cur"; fi
        return 0
    fi
    if echo "$cur" | grep -q "${want%/}"; then
        ok "已生效："
        echo "$cur" | sed 's/^ */    /'
    else
        bad "写进去了但 dockerd 还没生效（等几秒再 status 看看）"
        return 1
    fi
}

# ---------- 命令 ----------
cmd_status() {
    title "== 运行环境 =="
    if [ "$MODE" = direct ]; then
        ok "可写根分区：直接改 $LIVE（配置天然持久）"
    else
        ok "只读根分区：bind mount $LIVE  ⟵  $SRC"
        if mounted; then dim "挂载检查：正常"; else warn "挂载检查：掉了，跑一次 cn 会自动挂回来"; fi
    fi
    title "== 配置里的源 =="
    if [ -s "$SRC" ]; then grep -o 'https://[^"]*' "$SRC" | sed 's/^/    /'; else dim "(无)"; fi
    title "== dockerd 实际生效 =="
    if [ -n "$(mirrors_now)" ]; then mirrors_now | sed 's/^ */    /'; else dim "(无，走官方)"; fi
    title "== 开机自动恢复 =="
    if [ "$MODE" = direct ]; then
        dim "不需要（配置文件本来就在硬盘上）"
    elif [ -f "$RULE" ]; then
        ok "已安装：$RULE"
    else
        dim "未安装（重启后会回到官方源，建议 onboot）"
    fi
    echo
}

cmd_set() {
    [ $# -eq 0 ] && { bad "先给地址，例如：set https://docker.1ms.run"; return 1; }
    prepare
    render "$@" || return 1
    mount_on || return 1
    reload_docker || return 1
    verify
}

cmd_clear() {
    prepare
    render "" || return 1
    mount_on || return 1
    reload_docker || return 1
    verify
}

cmd_test() {
    prepare
    title "== 测源（清单拉取，含延迟）=="
    printf "    %-34s %-6s %s\n" "地址" "状态" "耗时"
    local m r code t
    for m in $POOL; do
        r=$(curl -s -m 8 -o /dev/null -w '%{http_code} %{time_total}' \
            -H 'Accept: application/vnd.oci.image.index.v1+json' "$m/v2/library/alpine/manifests/3.20" 2>/dev/null)
        code=${r% *}; t=${r#* }
        case "$code" in
            200|401|302|307) printf "    %-34s ${G}%-6s${N} %ss\n" "$m" "$code" "$t" ;;
            000|"")          printf "    %-34s ${R}%-6s${N}\n" "$m" "超时" ;;
            *)               printf "    %-34s ${Y}%-6s${N} %ss\n" "$m" "$code" "$t" ;;
        esac
    done
    dim "（401 是正常的：要临时 token，docker 会自动换）"
    echo
}

cmd_auto() {
    prepare
    title "== 测速并自动选前 3 =="
    local m r code t list="" sorted
    sorted=$(for m in $POOL; do
        r=$(curl -s -m 8 -o /dev/null -w '%{http_code} %{time_total}' \
            -H 'Accept: application/vnd.oci.image.index.v1+json' "$m/v2/library/alpine/manifests/3.20" 2>/dev/null)
        code=${r% *}; t=${r#* }
        is_ok "$code" && echo "$t $m"
    done | sort -n | head -3 | awk '{print $2}')
    for m in $sorted; do list="$list $m"; done
    [ -z "$list" ] && { bad "所有源都不通"; return 1; }
    dim "选中：$list"
    cmd_set $list
}

cmd_onboot() {
    if [ "$MODE" = direct ]; then
        dim "可写根分区，配置已持久，不需要开机钩子"
        return 0
    fi
    prepare
    cat > "$BOOTSH" <<'EOS'
#!/bin/sh
# 开机自动恢复 docker 镜像源（由 docker-mirror.sh 安装，别手改）
BASE=/mnt/data/docker-mirror
SRC=$BASE/daemon.json
LIVE=/etc/docker/daemon.json
LOG=$BASE/boot.log
exec >>"$LOG" 2>&1
echo "===== $(date '+%F %T') boot apply ====="
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do
    [ -s "$SRC" ] && break; sleep 1
done
if [ "$(stat -c %i "$LIVE" 2>/dev/null)" != "$(stat -c %i "$SRC" 2>/dev/null)" ]; then
    umount "$LIVE" 2>/dev/null
    if mount --bind "$SRC" "$LIVE"; then echo "bind ok"; else echo "bind FAILED"; fi
fi
for i in 1 2 3 4 5 6 7 8 9 10; do pidof dockerd >/dev/null 2>&1 && break; sleep 3; done
sleep 3
want=$(grep -o 'https://[^"]*' "$SRC" | head -1)
if [ -n "$want" ] && ! docker info 2>/dev/null | grep -q "${want%/}"; then
    kill -HUP "$(pidof dockerd)" && echo "reload: HUP ok"
fi
docker info 2>/dev/null | sed -n '/Registry Mirrors/,+3p'
echo "----- done -----"
EOS
    chmod +x "$BOOTSH"

    mkdir -p /etc/udev/rules.d
    cat > "$RULE" <<EOR
# 开机把 docker 镜像源重新挂上（HAOS 根分区只读，用 udev 当开机钩子）
ACTION=="add", SUBSYSTEM=="net", RUN+="/usr/bin/systemd-run --no-block --collect --unit=docker-mirror-boot /bin/sh $BOOTSH"
EOR
    udevadm control --reload-rules 2>/dev/null
    ok "已安装开机钩子：$RULE"
    dim "执行脚本：$BOOTSH   日志：$LOG"
}

cmd_offboot() {
    if [ "$MODE" = direct ]; then
        dim "可写根分区，本来就没有开机钩子"
        return 0
    fi
    rm -f "$RULE" "$BOOTSH"
    udevadm control --reload-rules 2>/dev/null
    ok "已卸载开机自动恢复"
}

cmd_install() {
    local preset=${1:-cn}
    title "== 安装 =="
    dim "环境：$MODE 模式  版本：$VER"
    case "$preset" in
        cn)     cmd_set $CN1 ;;
        cn2)    cmd_set $CN2 ;;
        global) cmd_clear ;;
        auto)   cmd_auto ;;
        *)      cmd_set "$@" ;;
    esac || return 1
    cmd_onboot
    echo
    cmd_status
}

menu() {
    while true; do
        clear 2>/dev/null
        printf "${B}── Docker 镜像源 ───────────────────────────${N}\n"
        printf "  当前：%s\n" "$(mirrors_now | tr '\n' ' ')"
        printf "${B}───────────────────────────────────────────${N}\n"
        cat <<'MENU'
  1) 国内源（推荐）
  2) 备用国内源
  3) 直连官方（清空镜像）
  4) 测速
  5) 测速并自动选最快 3 个
  6) 看详细状态
  7) 装开机自动恢复
  8) 卸载开机自动恢复
  q) 退出
MENU
        printf "选择: "
        read -r a
        case "$a" in
            1) cmd_set $CN1 ;;
            2) cmd_set $CN2 ;;
            3) cmd_clear ;;
            4) cmd_test ;;
            5) cmd_auto ;;
            6) cmd_status ;;
            7) cmd_onboot ;;
            8) cmd_offboot ;;
            q|Q) exit 0 ;;
        esac
        printf "\n回车继续..."; read -r _
    done
}

case "${1:-menu}" in
    status)     cmd_status ;;
    cn)         cmd_set $CN1 ;;
    cn2)        cmd_set $CN2 ;;
    global|off) cmd_clear ;;
    set)        shift; cmd_set "$@" ;;
    test)       cmd_test ;;
    auto)       cmd_auto ;;
    onboot)     cmd_onboot ;;
    offboot)    cmd_offboot ;;
    install)    shift; cmd_install "$@" ;;
    version|-v) echo "docker-mirror $VER ($MODE)" ;;
    menu|"")    menu ;;
    *)          printf "未知命令：%s\n" "$1"; sed -n '20,30p' "$0" ;;
esac
