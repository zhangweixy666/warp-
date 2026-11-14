#!/bin/sh
set -eu
# 注意：不使用 pipefail。Alpine ash/busybox 支持 pipefail，
# 它会让命令替换中的管道失败直接触发 set -e 退出，
# 导致版本兜底、下载失败提示等容错分支永远执行不到。

# ==========================================
# warp-go + shadowquic 一键部署
# 仅支持 Alpine Linux x86_64
# ==========================================

if [ ! -f /etc/alpine-release ]; then
    echo "[错误] 仅支持 Alpine Linux"; exit 1
fi

ARCH=$(uname -m)
if [ "$ARCH" != "x86_64" ] && [ "$ARCH" != "amd64" ]; then
    echo "[错误] 仅支持 x86_64 架构"; exit 1
fi
echo "[✓] 系统: Alpine Linux x86_64"

ACTION="${1:-install}"
case "$ACTION" in
    install)
        ACTION="all"
        ;;
    all)
        ;;
    warp)
        ;;
    quic)
        ;;
    sb-on)
        [ -x /usr/local/bin/sb-on ] || { echo "[错误] sb-on 尚未安装，请先运行默认安装"; exit 1; }
        exec /usr/local/bin/sb-on
        ;;
    sb-off)
        [ -x /usr/local/bin/sb-off ] || { echo "[错误] sb-off 尚未安装，请先运行默认安装"; exit 1; }
        exec /usr/local/bin/sb-off
        ;;
    sb-restart)
        [ -x /usr/local/bin/sb-restart ] || { echo "[错误] sb-restart 尚未安装，请先运行默认安装"; exit 1; }
        exec /usr/local/bin/sb-restart
        ;;
    singbox-install|singbox-manager|singbox-status|singbox-restart|singbox-warp-on|singbox-warp-off|singbox-backup|singbox-restore|singbox-remove)
        [ -x "/usr/local/bin/$ACTION" ] || { echo "[错误] $ACTION 尚未安装，请先运行默认安装"; exit 1; }
        exec "/usr/local/bin/$ACTION"
        ;;
    remove|uninstall)
        # 无管理标记说明配置可能属于其他项目（如 suoha-plus），拒绝删除避免误伤
        if [ -d /etc/shadowquic ] && [ ! -f /etc/shadowquic/.managed-by-warp-go ]; then
            echo "[!] /etc/shadowquic 未被本仓库管理（缺少 .managed-by-warp-go 标记）"
            echo "    可能被其他项目接管，为避免误删他人配置，已取消卸载。"
            echo "    确认要卸载请先执行: touch /etc/shadowquic/.managed-by-warp-go"
            exit 1
        fi
        rc-service shadowquic stop 2>/dev/null || true
        rc-service warp-go stop 2>/dev/null || true
        rc-update del shadowquic default 2>/dev/null || true
        rc-update del warp-go default 2>/dev/null || true
        pkill -9 -f '[/]usr/local/bin/shadowquic -c' 2>/dev/null || true
        pkill -9 -f '[/]usr/local/bin/shadowquic-daemon.sh' 2>/dev/null || true
        pkill -f '[/]usr/local/bin/warp -ip' 2>/dev/null || true
        rm -f /etc/init.d/shadowquic /etc/init.d/warp-go \
            /usr/local/bin/shadowquic /usr/local/bin/shadowquic-daemon.sh \
            /usr/local/bin/switch-quic /usr/local/bin/quic-manager \
            /usr/local/bin/warp /usr/local/bin/warpctl \
            /usr/local/bin/warp-manager /usr/local/bin/sb-on \
            /usr/local/bin/sb-off /usr/local/bin/sb-restart \
            /usr/local/bin/warp-keepalive.sh
        rm -rf /etc/shadowquic /opt/warp-go
        (crontab -l 2>/dev/null | grep -v warp-keepalive | crontab -) 2>/dev/null || true
        if [ -x /usr/local/bin/warp ] || [ -x /usr/local/bin/shadowquic ]; then
            echo "[!] 部分程序文件未能删除，请手动检查 /usr/local/bin/"
        else
            echo "[✓] 已卸载 WARP + ShadowQuic"
        fi
        exit 0
        ;;
    *)
        echo "用法: sh $0 [install|all|warp|quic|sb-on|sb-off|sb-restart|remove]"
        echo "  install/all  安装 WARP + ShadowQuic（默认，与原版一致）"
        echo "  warp         仅安装 WARP（SOCKS5 127.0.0.1:1080）"
        echo "  quic         仅安装 ShadowQuic（UDP 1443）"
        exit 2
        ;;
esac

apk update >/dev/null 2>&1 || true
apk add --no-cache curl jq procps bash dialog nano >/dev/null 2>&1 || true

WARP_DIR="/opt/warp-go"
WARP_BIN="/usr/local/bin/warp"
WARP_PORT=1080
WARP_DL_URL="https://github.com/zhangweixy666/warp-/releases/download/v1/warp"
# sing-box 管理器同步源，默认跟随上游 main 分支。
# 必须 export：singbox-install 是独立脚本，靠环境变量继承才能拿到钉版本值。
export SINGBOX_MANAGER_REF="${SINGBOX_MANAGER_REF:-main}"

# ---------- WARP ----------
find_warp() {
    if [ -f "$WARP_BIN" ] && [ "$(head -c 4 "$WARP_BIN" 2>/dev/null)" = "$(printf '\x7f\x45\x4c\x46')" ]; then
        echo "[✓] warp 已就绪"; return 0
    fi
    for p in /root/warp /home/warp /tmp/warp; do
        if [ -f "$p" ] && [ "$(head -c 4 "$p" 2>/dev/null)" = "$(printf '\x7f\x45\x4c\x46')" ]; then
            cp "$p" "$WARP_BIN" && chmod +x "$WARP_BIN"; echo "[✓] 使用本地 $p"; return 0
        fi
    done
    echo "[i] 下载 warp..."
    if ! curl -fsSL --connect-timeout 5 --max-time 120 -o /tmp/warp "$WARP_DL_URL" 2>/dev/null; then
        echo "[✗] warp 下载失败：无法连接 $WARP_DL_URL"
        echo "     请检查到 github.com 的连通性（DNS/网络），或手动将 warp 放到 /root/warp 后重试"
        exit 1
    fi
    if [ "$(head -c 4 /tmp/warp 2>/dev/null)" = "$(printf '\x7f\x45\x4c\x46')" ]; then
        mv /tmp/warp "$WARP_BIN" && chmod +x "$WARP_BIN"; echo "[✓] warp 下载完成"
    else
        echo "[✗] warp 下载失败：下载内容不是有效的 ELF 可执行文件"
        rm -f /tmp/warp
        exit 1
    fi
}

reg_warp() {
    mkdir -p "$WARP_DIR" && cd "$WARP_DIR"
    if [ -f reg.json ] && grep -q '"id"' reg.json 2>/dev/null; then
        echo "[✓] WARP 已注册"; return 0
    fi
    echo "[i] 注册 WARP..."
    "$WARP_BIN" -reg 2>&1 | grep -v "^$" || true
    if grep -q '"id"' reg.json 2>/dev/null; then echo "[✓] WARP 注册成功"
    else echo "[✗] WARP 注册失败"; exit 1; fi
}

start_warp() {
    if curl -6 -s --connect-timeout 3 https://ipv6.icanhazip.com -o /dev/null 2>/dev/null; then
        IP_MODE="6"; echo "[✓] IPv6 网络"
    else
        IP_MODE="4"; echo "[✓] IPv4 网络"
    fi
    if pgrep -f "$WARP_BIN -ip" >/dev/null 2>&1; then
        echo "[✓] WARP 已在运行"
    else
        echo "[i] 启动 WARP..."
        cd "$WARP_DIR"; nohup "$WARP_BIN" -ip "$IP_MODE" -l "127.0.0.1:$WARP_PORT" > warp.log 2>&1 &
        sleep 3
        if pgrep -f "$WARP_BIN -ip" >/dev/null 2>&1; then echo "[✓] WARP 启动成功"
        else echo "[✗] WARP 启动失败"; exit 1; fi
    fi
    WARP_IP=$(curl -x "socks5h://127.0.0.1:$WARP_PORT" -s --connect-timeout 5 --max-time 10 https://ipv4.icanhazip.com 2>/dev/null || echo "检测中...")
    echo "[✓] WARP 出口 IP: $WARP_IP"
}

setup_warp_keepalive() {
    cat > /usr/local/bin/warp-keepalive.sh << 'KEEP'
#!/bin/sh
W=/usr/local/bin/warp
pgrep -f "$W -ip" >/dev/null 2>&1 && exit 0
cd /opt/warp-go
curl -6 -s --connect-timeout 3 https://ipv6.icanhazip.com -o /dev/null 2>/dev/null && M=6 || M=4
nohup "$W" -ip "$M" -l 127.0.0.1:1080 > /opt/warp-go/warp.log 2>&1 &
KEEP
    chmod +x /usr/local/bin/warp-keepalive.sh
    (crontab -l 2>/dev/null | grep -v warp-keepalive; echo "* * * * * /usr/local/bin/warp-keepalive.sh >/dev/null 2>&1") | crontab - 2>/dev/null || true
    echo "[✓] WARP 保活已安装"
}

# ---------- shadowquic ----------
# 获取 shadowquic 官方最新 release tag：优先 GitHub API，失败时回退到 releases/latest 的 302 重定向。
fetch_shadowquic_version() {
    _v=$(curl -sL --connect-timeout 5 --max-time 12 https://api.github.com/repos/spongebob888/shadowquic/releases/latest 2>/dev/null \
        | grep '"tag_name"' | sed 's/.*"tag_name": *"\([^"]*\)".*/\1/' || true)
    if [ -z "$_v" ]; then
        _v=$(curl -s -o /dev/null -w '%{redirect_url}' --connect-timeout 5 --max-time 12 \
            https://github.com/spongebob888/shadowquic/releases/latest 2>/dev/null \
            | sed -n 's#.*/tag/##p' || true)
    fi
    printf '%s' "$_v"
}

# 读取已安装的 shadowquic 版本号（如 0.4.0）；未安装时输出为空。
installed_shadowquic_version() {
    [ -x /usr/local/bin/shadowquic ] || return 0
    /usr/local/bin/shadowquic --version 2>&1 | sed -n 's/.*[^0-9]\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\).*/\1/p' | head -1
}

# 自动拉取官方最新版并覆盖当前版本（已是最新则跳过，保持幂等）。
# 钉住版本：SHADOWQUIC_VERSION=v0.3.13 sh $0 quic
# 强制重装：SHADOWQUIC_FORCE=1 sh $0 quic
install_shadowquic() {
    SQ_TARGET="${SHADOWQUIC_VERSION:-}"
    if [ -n "$SQ_TARGET" ]; then
        case "$SQ_TARGET" in v*) ;; *) SQ_TARGET="v$SQ_TARGET" ;; esac
    else
        echo "[i] 获取 shadowquic 官方最新版本..."
        SQ_TARGET=$(fetch_shadowquic_version)
    fi

    SQ_CUR=$(installed_shadowquic_version)
    if [ -z "$SQ_TARGET" ]; then
        # 拿不到官方版本信息：不猜测、不降级；已有版本则保留，全新安装才用兜底版本
        if [ -n "$SQ_CUR" ]; then
            echo "[!] 无法获取官方最新版本信息（请检查到 github.com / api.github.com 的连通性）"
            echo "    保留当前版本 $SQ_CUR，未做任何改动"
            return 0
        fi
        SQ_TARGET="v0.4.0"
    fi

    if [ -n "$SQ_CUR" ] && [ "${SQ_TARGET#v}" = "$SQ_CUR" ] && [ "${SHADOWQUIC_FORCE:-0}" != "1" ]; then
        echo "[✓] shadowquic 已是最新版 $SQ_CUR（跳过重装）"
        return 0
    fi

    SQ_ASSET="shadowquic-x86_64-linux-musl"
    SQ_URL="https://github.com/spongebob888/shadowquic/releases/download/${SQ_TARGET}/${SQ_ASSET}"
    if [ -n "$SQ_CUR" ]; then
        echo "[i] shadowquic $SQ_CUR -> ${SQ_TARGET#v}，正在下载覆盖..."
    else
        echo "[i] 下载安装 shadowquic ${SQ_TARGET}..."
    fi

    SQ_TMP="/tmp/shadowquic.$$"
    SQ_CODE=$(curl -sL --connect-timeout 5 --max-time 300 -w '%{http_code}' -o "$SQ_TMP" "$SQ_URL" 2>/dev/null || true)
    if [ "$SQ_CODE" != "200" ]; then
        rm -f "$SQ_TMP"
        case "$SQ_CODE" in
            404)
                echo "[✗] shadowquic 版本 ${SQ_TARGET} 不存在：官方 release 没有该版本（HTTP 404）"
                echo "     请检查 SHADOWQUIC_VERSION 指定的版本号是否正确"
                ;;
            *)
                echo "[✗] shadowquic 下载失败：无法连接 github.com（版本 ${SQ_TARGET}，HTTP ${SQ_CODE:-无响应}）"
                echo "     请检查到 github.com 的连通性（DNS/网络），或手动将 shadowquic 放到 /usr/local/bin/shadowquic 后重试"
                ;;
        esac
        if [ -n "$SQ_CUR" ]; then
            echo "[!] 已保留当前可用版本：$SQ_CUR（未受影响）"
        fi
        exit 1
    fi

    if [ ! -s "$SQ_TMP" ] || [ "$(head -c 4 "$SQ_TMP" 2>/dev/null)" != "$(printf '\x7f\x45\x4c\x46')" ]; then
        echo "[✗] shadowquic 下载内容无效：不是 ELF 可执行文件（版本 ${SQ_TARGET}）"
        rm -f "$SQ_TMP"
        exit 1
    fi

    # 官方 release API 提供 sha256 摘要时做完整性校验（拿不到摘要则跳过，不假装校验过）
    if command -v sha256sum >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
        SQ_SHA=$(curl -sL --connect-timeout 5 --max-time 12 "https://api.github.com/repos/spongebob888/shadowquic/releases/tags/${SQ_TARGET}" 2>/dev/null \
            | jq -r --arg n "$SQ_ASSET" '.assets[]? | select(.name==$n) | (.digest // "")' 2>/dev/null | sed -n 's/^sha256://p' | head -1 || true)
        if [ -n "$SQ_SHA" ]; then
            SQ_GOT=$(sha256sum "$SQ_TMP" | awk '{print $1}' || true)
            if [ "$SQ_GOT" != "$SQ_SHA" ]; then
                echo "[✗] shadowquic SHA-256 校验失败：下载内容与官方摘要不一致"
                echo "     期望 $SQ_SHA"
                echo "     实际 $SQ_GOT"
                rm -f "$SQ_TMP"
                exit 1
            fi
            echo "[✓] SHA-256 校验通过"
        fi
    fi

    # 覆盖前备份旧版，便于回滚（备份名含时间戳）
    if [ -x /usr/local/bin/shadowquic ]; then
        cp -a /usr/local/bin/shadowquic "/usr/local/bin/shadowquic.bak-$(date +%Y%m%d-%H%M%S)" 2>/dev/null || true
    fi

    chmod 755 "$SQ_TMP"
    mv -f "$SQ_TMP" /usr/local/bin/shadowquic

    # 覆盖后回读版本号二次确认，防止“替换成功但未生效”的假成功
    SQ_NEW=$(installed_shadowquic_version)
    if [ "${SQ_TARGET#v}" != "$SQ_NEW" ]; then
        echo "[✗] shadowquic 版本确认失败：期望 ${SQ_TARGET#v}，实际 ${SQ_NEW:-未知}"
        echo "     请检查 /usr/local/bin 下是否还有其他 shadowquic 副本"
        exit 1
    fi

    if [ -n "$SQ_CUR" ]; then
        echo "[✓] shadowquic 已更新：$SQ_CUR -> $SQ_NEW"
    else
        echo "[✓] shadowquic 安装完成（$SQ_NEW）"
    fi

    # 正在运行的服务需重启才能加载新二进制；
    # 只有本仓库部署的服务（daemon 指向 shadowquic-daemon.sh 或带管理标记）才自动重启，
    # 避免重启被其他项目接管的同名服务。
    if [ -f /etc/init.d/shadowquic ] && rc-service shadowquic status >/dev/null 2>&1; then
        if grep -q 'shadowquic-daemon\.sh' /etc/init.d/shadowquic 2>/dev/null \
           || [ -f /etc/shadowquic/.managed-by-warp-go ]; then
            rc-service shadowquic restart >/dev/null 2>&1 || true
            echo "[✓] 已重启 ShadowQuic 服务以加载新版本"
        else
            echo "[i] 提示：服务正在运行，重启后新版本才生效：rc-service shadowquic restart"
        fi
    fi
}

config_shadowquic() {
    mkdir -p /etc/shadowquic
    # 已有配置时不覆盖（避免破坏现有部署或被其他项目接管的服务）。
    # 任一配置文件存在即视为已配置，只补齐缺失项，绝不覆盖已有文件。
    if [ -f /etc/shadowquic/server-direct.yaml ] || [ -f /etc/shadowquic/server-socks.yaml ]; then
        echo "[✓] ShadowQuic 配置已存在，跳过覆盖（仅补齐缺失项）"
        [ -f /etc/shadowquic/last-mode ] || echo "direct" > /etc/shadowquic/last-mode
        return 0
    fi
    cat > /etc/shadowquic/server-direct.yaml << 'YAML'
# ShadowQuic v0.4.x 服务端配置（直连出站）
# 字段结构与官方 0.4.x 一致；双文件由 last-mode 切换，文件名勿改
inbounds:
  - tag: sq-in
    type: shadowquic
    bind-addr: "[::]:1443"
    default-outbound: direct-out
    users:
      - username: "user1"
        password: "changeme"
    # 伪装域名：微软 / Akamai，非 Cloudflare 托管，且真实提供 HTTP/3
    server-name: "www.bing.com"
    jls-upstream:
      addr: "www.bing.com:443"
      rate-limit: 10000000
    alpn: ["h3"]
    zero-rtt: true
    congestion-control: bbr
    gso: true
    mtu-discovery: true
    # 高丢包网络：关掉黑洞检测，避免 MTU 被砸回 min-mtu 后 datagram 大包全丢
    blackhole-detection: false
    blackhole-threshold: 20
    initial-mtu: 1400
    min-mtu: 1280
    # 内存硬顶靠 receive-window，流数可放心放大；400 条并发会话才够浏览器用
    max-concurrent-bidi-streams: 400
    max-concurrent-uni-streams: 400
    stream-receive-window: 1572864
    receive-window: 6291456
    send-window: 8388608
outbounds:
  - tag: direct-out
    type: direct
    dns-strategy: prefer-ipv4
    tcp-keep-alive: true
router:
  default-outbound: direct-out
log-level: info
YAML
    cat > /etc/shadowquic/server-socks.yaml << 'YAML'
# ShadowQuic v0.4.x 服务端配置（经 WARP SOCKS5 出站）
# 字段结构与官方 0.4.x 一致；双文件由 last-mode 切换，文件名勿改
inbounds:
  - tag: sq-in
    type: shadowquic
    bind-addr: "[::]:1443"
    default-outbound: warp-out
    users:
      - username: "user1"
        password: "changeme"
    # 伪装域名：微软 / Akamai，非 Cloudflare 托管，且真实提供 HTTP/3
    server-name: "www.bing.com"
    jls-upstream:
      addr: "www.bing.com:443"
      rate-limit: 10000000
    alpn: ["h3"]
    zero-rtt: true
    congestion-control: bbr
    gso: true
    mtu-discovery: true
    # 高丢包网络：关掉黑洞检测，避免 MTU 被砸回 min-mtu 后 datagram 大包全丢
    blackhole-detection: false
    blackhole-threshold: 20
    initial-mtu: 1400
    min-mtu: 1280
    # 内存硬顶靠 receive-window，流数可放心放大；400 条并发会话才够浏览器用
    max-concurrent-bidi-streams: 400
    max-concurrent-uni-streams: 400
    stream-receive-window: 1572864
    receive-window: 6291456
    send-window: 8388608
outbounds:
  - tag: warp-out
    type: socks
    addr: "127.0.0.1:1080"
router:
  default-outbound: warp-out
log-level: info
YAML
    echo "direct" > /etc/shadowquic/last-mode
    chmod 600 /etc/shadowquic/server-direct.yaml /etc/shadowquic/server-socks.yaml
    touch /etc/shadowquic/.managed-by-warp-go
    echo "[✓] 配置创建完成"
}

setup_service() {
    mkdir -p /var/log/shadowquic
    cat > /etc/init.d/shadowquic << 'OPENRC'
#!/sbin/openrc-run
supervisor=supervise-daemon
name="ShadowQuic"
command="/usr/local/bin/shadowquic-daemon.sh"
pidfile="/run/$RC_SVCNAME.pid"
respawn_delay=5
respawn_max=0
output_log="/var/log/shadowquic-service.log"
error_log="/var/log/shadowquic-service.log"
OPENRC
    chmod +x /etc/init.d/shadowquic
    rc-update add shadowquic default >/dev/null 2>&1
    echo "[✓] 开机自启已设置"

    cat > /usr/local/bin/shadowquic-daemon.sh << 'DAEMON'
#!/bin/sh
MODE=$(cat /etc/shadowquic/last-mode 2>/dev/null || echo "direct")
CONF="/etc/shadowquic/server-${MODE}.yaml"
LOG="/var/log/shadowquic-${MODE}.log"
mkdir -p /var/log/shadowquic 2>/dev/null || true
# 用绝对路径调用，避免服务环境 PATH 差异导致启动失败
exec /usr/local/bin/shadowquic -c "$CONF" >> "$LOG" 2>&1
DAEMON
    chmod +x /usr/local/bin/shadowquic-daemon.sh
}

setup_quic_switch() {
    cat > /usr/local/bin/switch-quic << 'SWITCH'
#!/bin/sh
stop_all() {
    # 只操作本仓库管理的服务；不 pkill 外部进程
    # （同机可能有其他项目共用 /usr/local/bin/shadowquic 二进制）
    if [ -f /etc/shadowquic/.managed-by-warp-go ]; then
        rc-service shadowquic stop 2>/dev/null || true
    else
        echo "[!] /etc/shadowquic 未被本仓库管理，跳过 stop（避免影响其他项目）"
    fi
    sleep 2
}
case "${1:-}" in
    direct)  stop_all; echo "direct" > /etc/shadowquic/last-mode; rc-service shadowquic start; echo "已切换到直连出站" ;;
    socks)   stop_all; echo "socks" > /etc/shadowquic/last-mode; rc-service shadowquic start; echo "已切换到 SOCKS5 出站" ;;
    stop)    stop_all; echo "已停止" ;;
    restart) stop_all; rc-service shadowquic start; echo "已重启" ;;
    status)  echo "模式: $(cat /etc/shadowquic/last-mode 2>/dev/null)"; rc-service shadowquic status 2>/dev/null; ps aux | grep shadowquic | grep -v grep || echo "无进程" ;;
    log)     tail -30 "/var/log/shadowquic-$(cat /etc/shadowquic/last-mode 2>/dev/null || echo direct).log" 2>/dev/null || echo "无日志" ;;
    *)       echo "用法: switch-quic {direct|socks|stop|restart|status|log}" ;;
esac
SWITCH
    chmod +x /usr/local/bin/switch-quic
}

setup_warp_commands() {
    # warpctl
    cat > /usr/local/bin/warpctl << 'CTL'
#!/bin/sh
case "${1:-status}" in
    status|st) P=$(pgrep -f "/usr/local/bin/warp -ip" | head -1); [ -n "$P" ] && echo "运行中 PID=$P 出口IP=$(curl -x socks5h://127.0.0.1:1080 -s --connect-timeout 3 https://ipv4.icanhazip.com 2>/dev/null || echo ?)" || echo "未运行";;
    restart|re)
        pkill -f '[/]usr/local/bin/warp -ip' 2>/dev/null || true
        sleep 1
        cd /opt/warp-go
        curl -6 -s --connect-timeout 3 https://ipv6.icanhazip.com -o /dev/null 2>/dev/null && M=6 || M=4
        nohup /usr/local/bin/warp -ip "$M" -l 127.0.0.1:1080 > /opt/warp-go/warp.log 2>&1 &
        sleep 3
        curl -x socks5h://127.0.0.1:1080 -s --connect-timeout 5 https://ipv4.icanhazip.com
        ;;
    ip) curl -x socks5h://127.0.0.1:1080 -s --connect-timeout 5 https://ipv4.icanhazip.com 2>/dev/null || echo "不可用";;
    log) tail -30 /opt/warp-go/warp.log 2>/dev/null || echo "无日志";;
    *) echo "用法: warpctl status|restart|ip|log";;
esac
CTL
    chmod +x /usr/local/bin/warpctl

    # sing-box 开关脚本
    cat > /usr/local/bin/sb-on << 'SBON'
#!/bin/sh
set -eu
CONFIG=/etc/sing-box/config.json
BIN=/usr/local/bin/sing-box
[ -f "$CONFIG" ] || { echo "[错误] 未找到 $CONFIG"; exit 1; }
[ -x "$BIN" ] || { echo "[错误] 未找到 $BIN"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "[错误] 未找到 jq"; exit 1; }
mkdir -p /etc/sing-box/backups
cp -p "$CONFIG" "/etc/sing-box/backups/config.json.before-warp-$(date +%Y%m%d_%H%M%S)"
jq 'if any(.outbounds[]?; .tag == "warp") then . else .outbounds += [{"type":"socks","tag":"warp","server":"127.0.0.1","server_port":1080,"version":"5"}] end | .route.final = "warp"' "$CONFIG" > "$CONFIG.tmp"
"$BIN" check -c "$CONFIG.tmp"
# 保持 600：配置含凭据，直接 mv 会放宽为 644
chmod 600 "$CONFIG.tmp" 2>/dev/null || true
mv "$CONFIG.tmp" "$CONFIG"
mkdir -p /var/log/sing-box
rc-service sing-box restart >/dev/null 2>&1 || rc-service sing-box start >/dev/null 2>&1
sleep 1
if rc-service sing-box status >/dev/null 2>&1 && pgrep -x sing-box >/dev/null 2>&1; then
    echo "[✓] sing-box 已接入 WARP"
else
    echo "[✗] sing-box 启动失败，查看日志: tail -n 50 /var/log/sing-box/sing-box.log"
    exit 1
fi
SBON
    chmod +x /usr/local/bin/sb-on

    cat > /usr/local/bin/sb-off << 'SBOFF'
#!/bin/sh
set -eu
CONFIG=/etc/sing-box/config.json
BIN=/usr/local/bin/sing-box
[ -f "$CONFIG" ] || { echo "[错误] 未找到 $CONFIG"; exit 1; }
[ -x "$BIN" ] || { echo "[错误] 未找到 $BIN"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "[错误] 未找到 jq"; exit 1; }
mkdir -p /etc/sing-box/backups
cp -p "$CONFIG" "/etc/sing-box/backups/config.json.before-direct-$(date +%Y%m%d_%H%M%S)"
jq 'del(.outbounds[]? | select(.tag == "warp")) | if .route.final == "warp" then .route.final = "direct" else . end' "$CONFIG" > "$CONFIG.tmp"
"$BIN" check -c "$CONFIG.tmp"
# 保持 600：配置含凭据，直接 mv 会放宽为 644
chmod 600 "$CONFIG.tmp" 2>/dev/null || true
mv "$CONFIG.tmp" "$CONFIG"
mkdir -p /var/log/sing-box
rc-service sing-box restart >/dev/null 2>&1 || rc-service sing-box start >/dev/null 2>&1
sleep 1
if rc-service sing-box status >/dev/null 2>&1 && pgrep -x sing-box >/dev/null 2>&1; then
    echo "[✓] sing-box 已切换为直连"
else
    echo "[✗] sing-box 启动失败，查看日志: tail -n 50 /var/log/sing-box/sing-box.log"
    exit 1
fi
SBOFF
    chmod +x /usr/local/bin/sb-off
    cat > /usr/local/bin/sb-restart << 'SBRESTART'
#!/bin/sh
set -eu
B=/usr/local/bin/sing-box
C=/etc/sing-box/config.json
[ -x "$B" ] || { echo "[错误] sing-box 未安装，请先运行 singbox-install"; exit 1; }
[ -f "$C" ] || { echo "[错误] 未找到 $C"; exit 1; }
"$B" check -c "$C"
mkdir -p /var/log/sing-box
rc-service sing-box restart 2>/dev/null || rc-service sing-box start
sleep 1
if rc-service sing-box status >/dev/null 2>&1 && pgrep -x sing-box >/dev/null 2>&1; then
    echo "[✓] sing-box 已重启"
else
    echo "[✗] sing-box 启动失败，查看日志: tail -n 50 /var/log/sing-box/sing-box.log"
    exit 1
fi
SBRESTART
    chmod +x /usr/local/bin/sb-restart

    # 总管理面板
    cat > /usr/local/bin/warp-manager << 'WMANAGER'
#!/bin/sh
RED='\033[0;31m'; GREEN='\033[0;32m'; CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'
pause() { read -r -p "按回车返回..." _; }
while true; do
    clear
    MODE=$(cat /etc/shadowquic/last-mode 2>/dev/null || echo "未安装")
    WARP_STATE=$(pgrep -f '[/]usr/local/bin/warp -ip' >/dev/null 2>&1 && echo "运行中" || echo "已停止")
    SQ_STATE=$(pgrep -f '[/]usr/local/bin/shadowquic -c' >/dev/null 2>&1 && echo "运行中" || echo "已停止")
    echo -e "${BOLD}========================================${NC}"
    echo -e "${BOLD}      WARP + ShadowQuic 管理面板${NC}"
    echo -e "${BOLD}========================================${NC}"
    echo "WARP: $WARP_STATE | ShadowQuic: $SQ_STATE | 模式: $MODE"
    echo ""
    echo "1. WARP 状态"
    echo "2. 重启 WARP"
    echo "3. ShadowQuic 直连出站"
    echo "4. ShadowQuic SOCKS5 出站"
    echo "5. ShadowQuic 状态"
    echo "6. ShadowQuic 日志"
    echo "7. 打开 ShadowQuic 面板"
    echo "8. Sing-box 接入 WARP"
    echo "9. Sing-box 断开 WARP"
    echo "0. 退出"
    echo ""
    read -r -p "请选择 [0-9]: " choice
    case "$choice" in
        1) warpctl status; pause;;
        2) warpctl restart; pause;;
        3) switch-quic direct; pause;;
        4) switch-quic socks; pause;;
        5) switch-quic status; pause;;
        6) switch-quic log; pause;;
        7) exec quic-manager;;
        8) sb-on; pause;;
        9) sb-off; pause;;
        0) exit 0;;
        *) echo -e "${RED}无效选项${NC}"; sleep 1;;
    esac
done
WMANAGER
    chmod +x /usr/local/bin/warp-manager
    echo "[✓] warp-manager 已安装"
}

# ---------- 可选 sing-box 1.13.14 模块 ----------
setup_singbox_commands() {
    cat > /usr/local/bin/singbox-install << 'SBI'
#!/bin/sh
set -eu
M=/usr/local/bin/singbox-manager.sh
# 自动同步上游仓库最新版：默认跟随 main 分支。
# 需要钉住版本时：SINGBOX_MANAGER_REF=<commit-sha> singbox-install
MANAGER_REF="${SINGBOX_MANAGER_REF:-main}"
REPO=zhangweixy666/-singbox1.3.x-vless-anytls
U=https://raw.githubusercontent.com/$REPO/$MANAGER_REF/singbox-manager.sh
TMP="$M.tmp.$$"
trap 'rm -f "$TMP"' EXIT INT TERM
echo "[i] 同步 sing-box 管理器（$REPO @ $MANAGER_REF）..."
if ! curl -fsSL --connect-timeout 5 --max-time 120 "$U" -o "$TMP" 2>/dev/null; then
    rm -f "$TMP"
    if [ -x "$M" ]; then
        echo "[!] 同步失败：无法连接 $U"
        echo "    继续使用本地已有版本：$M"
    else
        echo "[✗] 同步失败：无法连接 $U"
        echo "    且本地无可用管理器，请检查网络连通性后重试"
        exit 1
    fi
else
    if [ ! -s "$TMP" ] || ! head -n 1 "$TMP" | grep -q '^#!/bin/sh$'; then
        rm -f "$TMP"
        if [ -x "$M" ]; then
            echo "[!] 下载内容无效（不是 #!/bin/sh 脚本），继续使用本地已有版本"
        else
            echo "[✗] 下载内容无效：$U 返回的不是 sing-box 管理器脚本"
            exit 1
        fi
    elif [ ! -s "$M" ] || ! cmp -s "$TMP" "$M"; then
        mv "$TMP" "$M"
        chmod 755 "$M"
        echo "[✓] sing-box 管理器已更新到最新版"
    else
        rm -f "$TMP"
        echo "[✓] sing-box 管理器已是最新版"
    fi
fi
if [ -x /usr/local/bin/sing-box ]; then
    echo "[✓] sing-box 已安装"
else
    "$M" install
fi
echo "[✓] sing-box 模块安装完成"
echo "可用命令: singbox-manager singbox-status singbox-restart"
SBI
    chmod +x /usr/local/bin/singbox-install

    cat > /usr/local/bin/singbox-manager << 'SBM'
#!/bin/sh
set -eu
M=/usr/local/bin/singbox-manager.sh
# 每次调用先同步上游最新版管理脚本；不会因为同步而更新已有 sing-box 二进制。
# 同步失败时 singbox-install 会保留本地版本并继续，因此这里不阻断原命令。
/usr/local/bin/singbox-install
if [ ! -x "$M" ]; then
    echo "[✗] 管理器不存在，无法执行: $M" >&2
    exit 1
fi
exec "$M" "$@"
SBM
    chmod +x /usr/local/bin/singbox-manager

    cat > /usr/local/bin/singbox-status << 'SBS'
#!/bin/sh
set +e
echo "=== sing-box 状态 ==="
if [ -x /usr/local/bin/sing-box ]; then
    /usr/local/bin/sing-box version 2>/dev/null | head -1
else
    echo "二进制未安装"
fi
if pgrep -f '[s]ing-box run' >/dev/null 2>&1; then echo "进程: 运行中"; else echo "进程: 未运行"; fi
if [ -f /etc/sing-box/config.json ] && [ -x /usr/local/bin/sing-box ]; then
    /usr/local/bin/sing-box check -c /etc/sing-box/config.json
else
    echo "配置不存在或二进制未安装"
fi
rc-service sing-box status 2>/dev/null || true
SBS
    chmod +x /usr/local/bin/singbox-status

    cat > /usr/local/bin/singbox-restart << 'SBR'
#!/bin/sh
set -eu
B=/usr/local/bin/sing-box
C=/etc/sing-box/config.json
[ -x "$B" ] || { echo "[错误] sing-box 未安装"; exit 1; }
[ -f "$C" ] || { echo "[错误] 配置不存在"; exit 1; }
"$B" check -c "$C"
mkdir -p /var/log/sing-box
rc-service sing-box restart 2>/dev/null || rc-service sing-box start
sleep 1
if rc-service sing-box status >/dev/null 2>&1 && pgrep -x sing-box >/dev/null 2>&1; then
    echo "[✓] sing-box 已重启"
else
    echo "[✗] sing-box 启动失败，查看日志: tail -n 50 /var/log/sing-box/sing-box.log"
    exit 1
fi
SBR
    chmod +x /usr/local/bin/singbox-restart

    cat > /usr/local/bin/singbox-backup << 'SBB'
#!/bin/sh
set -eu
C=/etc/sing-box/config.json
[ -f "$C" ] || { echo "[错误] 配置不存在"; exit 1; }
D=/etc/sing-box/backups
mkdir -p "$D"
T=$(date +%Y%m%d_%H%M%S)
cp -p "$C" "$D/config.json.$T"
[ ! -f /etc/sing-box/params.env ] || cp -p /etc/sing-box/params.env "$D/params.env.$T"
echo "[✓] 已备份: $D/config.json.$T"
SBB
    chmod +x /usr/local/bin/singbox-backup

    cat > /usr/local/bin/singbox-restore << 'SBRST'
#!/bin/sh
set -eu
D=/etc/sing-box/backups
C=/etc/sing-box/config.json
[ -d "$D" ] || { echo "[错误] 没有备份目录"; exit 1; }
B=$(ls -1t "$D"/config.json.* 2>/dev/null | head -1 || true)
[ -n "$B" ] || { echo "[错误] 没有可恢复的备份"; exit 1; }
cp -p "$C" "$C.before-restore.$(date +%Y%m%d_%H%M%S)" 2>/dev/null || true
cp -p "$B" "$C"
if /usr/local/bin/sing-box check -c "$C"; then
    rc-service sing-box restart 2>/dev/null || true
    echo "[✓] 已恢复: $B"
else
    echo "[✗] 恢复后的配置校验失败，保留当前文件备份"
    exit 1
fi
SBRST
    chmod +x /usr/local/bin/singbox-restore

    cat > /usr/local/bin/singbox-warp-on << 'SBWO'
#!/bin/sh
exec /usr/local/bin/sb-on
SBWO
    chmod +x /usr/local/bin/singbox-warp-on

    cat > /usr/local/bin/singbox-warp-off << 'SBWF'
#!/bin/sh
exec /usr/local/bin/sb-off
SBWF
    chmod +x /usr/local/bin/singbox-warp-off

    cat > /usr/local/bin/singbox-remove << 'SBRM'
#!/bin/sh
set -eu
rc-service sing-box stop 2>/dev/null || true
rc-update del sing-box default 2>/dev/null || true
rm -f /etc/init.d/sing-box /usr/local/bin/sing-box /usr/local/bin/singbox-manager.sh
rm -f /usr/local/bin/singbox-install /usr/local/bin/singbox-manager
rm -f /usr/local/bin/singbox-status /usr/local/bin/singbox-restart
rm -f /usr/local/bin/singbox-backup /usr/local/bin/singbox-restore
rm -f /usr/local/bin/singbox-warp-on /usr/local/bin/singbox-warp-off /usr/local/bin/singbox-remove
echo "[✓] sing-box 程序和服务已删除"
echo "配置、证书和备份仍保留在 /etc/sing-box/"
SBRM
    chmod +x /usr/local/bin/singbox-remove
}

setup_quic_commands() {
    setup_quic_switch
    # quic-manager
    cat > /usr/local/bin/quic-manager << 'MANAGER'
#!/bin/sh
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'
stop_all() {
    # 只操作本仓库管理的服务；不 pkill 外部进程
    # （同机可能有其他项目共用 /usr/local/bin/shadowquic 二进制）
    if [ -f /etc/shadowquic/.managed-by-warp-go ]; then
        rc-service shadowquic stop 2>/dev/null || true
    else
        echo "[!] /etc/shadowquic 未被本仓库管理，跳过 stop（避免影响其他项目）"
    fi
    sleep 2
}
show_menu() {
    while true; do
        MODE=$(cat /etc/shadowquic/last-mode 2>/dev/null || echo "direct")
        if pgrep -f 'shadowquic -c' >/dev/null 2>&1; then RUNNING="${GREEN}● 运行中${NC}"; else RUNNING="${RED}● 已停止${NC}"; fi
        clear
        echo -e "${BOLD}╔══════════════════════════════════════╗${NC}"
        echo -e "${BOLD}║        ShadowQuic 管理面板          ║${NC}"
        echo -e "${BOLD}╚══════════════════════════════════════╝${NC}"
        echo ""
        echo -e "  ${CYAN}状态:${NC} ${RUNNING}    ${CYAN}端口:${NC} 1443"
        echo -e "  ${CYAN}模式:${NC} $(echo $MODE | sed 's/direct/直连出站/;s/socks/SOCKS5出站/')"
        echo ""
        echo -e "  ${BOLD}1.${NC} 切换到直连出站"
        echo -e "  ${BOLD}2.${NC} 切换到 SOCKS5 出站"
        echo -e "  ${BOLD}3.${NC} 重启服务"
        echo -e "  ${BOLD}4.${NC} 停止服务"
        echo -e "  ${BOLD}5.${NC} 查看日志"
        echo -e "  ${BOLD}6.${NC} 编辑配置"
        echo -e "  ${BOLD}7.${NC} 修改用户名密码"
        echo -e "  ${BOLD}0.${NC} 退出"
        echo ""
        read -p "  $(echo -e $CYAN)请选择 [0-7]:$(echo -e $NC) " choice
        case "$choice" in
            1) stop_all; echo "direct" > /etc/shadowquic/last-mode; rc-service shadowquic start; sleep 2; echo -e "${GREEN}✓ 已切换${NC}"; read -p "按回车返回...";;
            2) stop_all; echo "socks" > /etc/shadowquic/last-mode; rc-service shadowquic start; sleep 2; echo -e "${GREEN}✓ 已切换${NC}"; read -p "按回车返回...";;
            3) stop_all; rc-service shadowquic start; sleep 2; echo -e "${GREEN}✓ 已重启${NC}"; read -p "按回车返回...";;
            4) stop_all; echo -e "${GREEN}✓ 已停止${NC}"; read -p "按回车返回...";;
            5) tail -30 "/var/log/shadowquic-$(cat /etc/shadowquic/last-mode 2>/dev/null || echo direct).log" 2>/dev/null || echo "无日志"; read -p "按回车返回...";;
            6) echo "  1) server-direct.yaml"; echo "  2) server-socks.yaml"; read -p "选择 [1-2]: " c; [ "$c" = "1" ] && nano /etc/shadowquic/server-direct.yaml; [ "$c" = "2" ] && nano /etc/shadowquic/server-socks.yaml; read -p "重启? [Y/n]: " ra; case "$ra" in n|N) ;; *) stop_all; rc-service shadowquic start; sleep 2; esac; read -p "按回车返回...";;
            7) echo "  1) 直连"; echo "  2) SOCKS5"; read -p "选择 [1-2]: " p; [ "$p" = "1" ] && nano /etc/shadowquic/server-direct.yaml; [ "$p" = "2" ] && nano /etc/shadowquic/server-socks.yaml; read -p "重启? [Y/n]: " ra2; case "$ra2" in n|N) ;; *) stop_all; rc-service shadowquic start; sleep 2; esac; read -p "按回车返回...";;
            0) echo -e "${GREEN}再见${NC}"; exit 0;;
            *) echo -e "${RED}无效选择${NC}"; sleep 1;;
        esac
    done
}
[ ! -f /usr/local/bin/shadowquic ] && echo -e "${RED}shadowquic 未安装${NC}" && exit 1
show_menu
MANAGER
    chmod +x /usr/local/bin/quic-manager
    echo "[✓] quic-manager 已安装"
}

# ---------- 主流程 ----------
echo ""
echo "========================================"
case "$ACTION" in
    all)
        echo "   warp-go + shadowquic 一键部署"
        echo "   仅支持 Alpine Linux x86_64"
        ;;
    warp)
        echo "   仅安装 WARP（不安装 ShadowQuic）"
        echo "   仅支持 Alpine Linux x86_64"
        ;;
    quic)
        echo "   仅安装 ShadowQuic（不安装 WARP）"
        echo "   仅支持 Alpine Linux x86_64"
        ;;
esac
echo "========================================"
echo ""

case "$ACTION" in
    all)
        find_warp
        reg_warp
        start_warp
        install_shadowquic
        config_shadowquic
        setup_service
        setup_warp_commands
        setup_quic_commands
        setup_singbox_commands
        ;;
    warp)
        find_warp
        reg_warp
        start_warp
        setup_warp_commands
        ;;
    quic)
        install_shadowquic
        config_shadowquic
        setup_service
        setup_quic_commands
        ;;
esac

start_shadowquic_checked() {
    rc-service shadowquic start 2>/dev/null || true
    sleep 2
    # 用服务状态 + pidfile 精确判断，避免把同机其他项目的 shadowquic 进程误判为本服务
    if rc-service shadowquic status >/dev/null 2>&1 \
       && [ -s /run/shadowquic.pid ] \
       && kill -0 "$(cat /run/shadowquic.pid 2>/dev/null)" 2>/dev/null; then
        echo "[✓] ShadowQuic 启动成功"
    else
        echo "[✗] ShadowQuic 启动失败，请检查日志: tail -n 50 /var/log/shadowquic-service.log"
    fi
}
case "$ACTION" in
    all|quic) start_shadowquic_checked ;;
esac

# 保活
case "$ACTION" in
    all|warp)
        setup_warp_keepalive
        ;;
esac

# 安全提示：默认凭据
if [ "$ACTION" = "all" ] || [ "$ACTION" = "quic" ]; then
    echo ""
    echo "[安全提示] ShadowQuic 默认用户名/密码为 user1/changeme，"
    echo "           请立即用 quic-manager 菜单「修改用户名密码」修改，"
    echo "           或在云安全组限制 UDP 1443 来源 IP。"
fi
if [ "$ACTION" = "warp" ]; then
    echo ""
    echo "========================================"
    echo "   WARP 安装完成！"
    echo "========================================"
    echo ""
    echo "WARP SOCKS5: socks5://127.0.0.1:$WARP_PORT"
    echo ""
    echo "管理命令:"
    echo "  warpctl status|restart|ip|log"
    echo ""
    echo "提示: 如需 ShadowQuic，运行: sh $0 quic"
elif [ "$ACTION" = "quic" ]; then
    echo ""
    echo "========================================"
    echo "   ShadowQuic 安装完成！"
    echo "========================================"
    echo ""
    echo "ShadowQuic: 端口 1443  用户: user1  密码: changeme"
    echo ""
    echo "管理命令:"
    echo "  quic-manager"
    echo "  switch-quic {direct|socks|status|log|restart}"
    echo ""
    echo "提示: 如需 WARP 出站（SOCKS5 127.0.0.1:1080），运行: sh $0 warp"
else
    echo ""
    echo "========================================"
    echo "   部署完成！"
    echo "========================================"
    echo ""
    echo "WARP SOCKS5: socks5://127.0.0.1:$WARP_PORT"
    echo "ShadowQuic: 端口 1443  用户: user1  密码: changeme"
    echo ""
    echo "管理命令:"
    echo "  warpctl status|restart|ip|log"
    echo "  quic-manager"
    echo "  switch-quic {direct|socks|status|log|restart}"
fi
