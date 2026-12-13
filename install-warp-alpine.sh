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
    remove|uninstall|migrate-warp) ;;
    *) echo '用法: all|warp|quic|migrate-warp|remove|singbox-install' >&2; exit 2 ;;
esac
[ "$(id -u)" = 0 ] || { echo '需要 root' >&2; exit 1; }
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
umask 077
if [ "$ACTION" != remove ] && [ "$ACTION" != uninstall ]; then
    apk add --no-cache python3 py3-yaml curl ca-certificates iproute2 procps logrotate nano bash jq dialog openrc
fi
TMPDIR=$(mktemp -d /tmp/warp-alpine.XXXXXXXX)
trap 'rm -rf "$TMPDIR"' EXIT
trap 'exit 1' INT TERM HUP
cat > "$TMPDIR/manager.py" <<'WARP_PY'
# Managed Alpine deployment. Invoked by the bootstrap and installed commands.
import copy, fcntl, getpass, hashlib, json, os, re, secrets, shutil, subprocess, sys, tempfile, time
from pathlib import Path
import yaml

B = Path("/usr/local/bin")
Q = Path("/etc/shadowquic")
W = Path("/opt/warp-go")
I = Path("/etc/init.d")
L = Path("/etc/logrotate.d")
D = Path("/var/lib/warp-alpine")
SQ = "shadowquic"
WG = "warp-go"
MARK = ".managed-by-warp-go"
MANAGED = "# managed: warp-alpine-v3"
MODES = ("direct", "socks", "hybrid")
PROFILES = {"small": (400, 1.5, 6, 8), "balanced": (500, 2, 8, 12), "fast": (1000, 4, 16, 24)}
WARP_SHA = "32f8c988a0ea72913dd1c4222adfe3b2c9dbed93d0aa0243a5d9ec957aeae3a0"
SQ_SHA = "394decdc83e8f681ad2a30d158383381a34341cfa58d6b165f760a1385eb3630"
ASSET = "shadowquic-x86_64-linux-musl"


def require(ok, msg, code=1):
    if not ok:
        print("错误:", msg, file=sys.stderr)
        raise SystemExit(code)


def run(*args, check=True, timeout=45, **kw):
    return subprocess.run(list(map(str, args)), check=check, timeout=timeout, text=True, **kw)


def out(*a, **kw):
    return run(*a, capture_output=True, **kw).stdout.strip()


def conf(m):
    return Q / ("server-" + m + ".yaml")


def mode():
    m = (
        (Q / "last-mode").read_text().strip()
        if (Q / "last-mode").exists()
        else next((i for i in MODES if conf(i).exists()), "direct")
    )
    require(m in MODES, "last-mode 无效", 3)
    return m


def atomic(path, data, perm=0o600):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        try:
            if isinstance(data, Path):
                with data.open("rb") as src:
                    shutil.copyfileobj(src, f)
            else:
                f.write(data.encode() if isinstance(data, str) else data)
            f.flush()
            os.fchmod(f.fileno(), perm)
            os.fsync(f.fileno())
            os.replace(f.name, path)
        finally:
            Path(f.name).unlink(missing_ok=True)


def digest(p):
    h = hashlib.sha256()
    with p.open("rb") as f:
        for chunk in iter(lambda: f.read(131072), b""):
            h.update(chunk)
    return h.hexdigest()


def fetch(url, target, expected):
    require(re.fullmatch("[a-f0-9]{64}", expected), "无有效 SHA-256，取消安装", 5)
    run(
        "curl",
        "--proto",
        "=https",
        "--proto-redir",
        "=https",
        "-fsSL",
        "--retry",
        "2",
        "--connect-timeout",
        "8",
        "--max-time",
        "120",
        url,
        "-o",
        target,
        timeout=380,
    )
    require(digest(target) == expected, "SHA-256 不匹配: " + target.name, 5)


def binary(service, tmp):
    if service == WG:
        p = B / "warp"
        sha = WARP_SHA
        url = "https://github.com/zhangweixy666/warp-/releases/download/v1/warp"
    else:
        p = B / SQ
        tag = os.getenv("SHADOWQUIC_VERSION", "0.4.15").removeprefix("v")
        require(
            re.fullmatch(r"0\.4\.\d+", tag) and int(tag.split(".")[-1]) >= 15,
            "需要 0.4.15 或更新的 0.4.x",
            2,
        )
        url = f"https://github.com/spongebob888/shadowquic/releases/download/v{tag}/{ASSET}"
        sha = SQ_SHA if tag == "0.4.15" else os.getenv("SHADOWQUIC_SHA256", "")
        require(re.fullmatch("[a-f0-9]{64}", sha), "其他版本必须指定 SHADOWQUIC_SHA256", 5)
    if (
        p.is_file()
        and digest(p) == sha
        and os.access(p, os.X_OK)
        and not (service == SQ and os.getenv("SHADOWQUIC_FORCE") == "1")
    ):
        return {}
    target = tmp / p.name
    fetch(url, target, sha)
    target.chmod(0o755)
    if service == SQ:
        require(out(target, "-V").split()[-1] == tag, "下载版本不匹配", 5)
    return {p: (target, 0o755)}


def profile(ib, name):
    require(name in PROFILES, "档位 small/balanced/fast", 2)
    count, stream, rx, tx = PROFILES[name]
    ib.update(
        {
            "max-concurrent-bidi-streams": count,
            "max-concurrent-uni-streams": count,
            "stream-receive-window": int(stream * 1048576),
            "receive-window": rx * 1048576,
            "send-window": tx * 1048576,
        }
    )


def fresh():
    ib = {
        "tag": "sq-in",
        "type": "shadowquic",
        "bind-addr": "[::]:1443",
        "users": [{"username": "u" + secrets.token_hex(4), "password": secrets.token_urlsafe(24)}],
        "server-name": "www.bing.com",
        "jls-upstream": {"addr": "www.bing.com:443", "rate-limit": 10000000},
        "alpn": ["h3"],
        "zero-rtt": True,
        "congestion-control": "bbr",
        "gso": True,
        "mtu-discovery": True,
        "blackhole-detection": False,
        "blackhole-threshold": 20,
        "initial-mtu": 1400,
        "min-mtu": 1280,
    }
    profile(ib, os.getenv("SQ_PROFILE", "small"))
    return {"inbounds": [ib], "log-level": "warn"}


def inbound(c):
    a = c.get("inbounds", [])
    require(
        len(a) == 1 and a[0].get("type") == "shadowquic" and a[0].get("users"),
        "仅支持单 ShadowQUIC 入站模板",
        3,
    )
    return a[0]


def routed(base, m):
    c = copy.deepcopy(base)
    ib = inbound(c)
    require(
        not set(c.get("router") or {}) - {"default-outbound"}
        or c.get("router", {}).get("src") == HYBRID,
        "自定义路由需要人工补配置",
        3,
    )
    direct = {
        "type": "direct",
        "tag": "direct-out",
        "dns-strategy": "prefer-ipv4",
        "tcp-keep-alive": True,
    }
    socks = {"type": "socks", "tag": "warp-out", "addr": "127.0.0.1:1080"}
    c["outbounds"] = {"direct": [direct], "socks": [socks], "hybrid": [socks, direct]}[m]
    tag = c["outbounds"][0]["tag"]
    ib["default-outbound"] = tag
    c["router"] = {"src": HYBRID} if m == "hybrid" else {"default-outbound": tag}
    return c


HYBRID = 'return function(ctx)\n  if ctx.network_type == "udp" then return "direct-out" end\n  return "warp-out"\nend\n'


def encode(c):
    inbound(c)
    return yaml.safe_dump(c, sort_keys=False, allow_unicode=True)


def load(p):
    c = yaml.safe_load(p.read_text())
    inbound(c)
    return c


def configs():
    m = mode()
    existing = {i: load(conf(i)) for i in MODES if conf(i).exists()}
    base = existing.get(m) or next(iter(existing.values()), None) or fresh()
    changes = {conf(i): (encode(routed(base, i)), 0o600) for i in MODES if i not in existing}
    if not (Q / "last-mode").exists():
        changes[Q / "last-mode"] = (m + "\n", 0o600)
    if any(u.get("password") == "changeme" for c in existing.values() for u in inbound(c)["users"]):
        print("警告：旧配置仍有默认密码，请立即运行 switch-quic passwd。")
    return changes


def update(kind, value):
    docs = {conf(m): load(conf(m)) for m in MODES}
    for c in docs.values():
        ib = inbound(c)
        if kind == "profile":
            profile(ib, value)
        elif kind == "level":
            require(value in ("warn", "info", "debug", "error"), "日志等级无效", 2)
            c["log-level"] = value
        elif kind == "passwd":
            require(
                len(ib["users"]) == 1 and not ib.get("user-store"),
                "多用户或 user-store 请手动管理",
                3,
            )
            name, password = value
            require(name.strip() and len(password) >= 16, "用户名不能为空，密码至少 16 字符", 2)
            ib["users"][0].update(username=name, password=password)
        else:
            raise ValueError(kind)
    return {p: (encode(c), 0o600) for p, c in docs.items()}


def rc(s, cmd):
    return run("rc-service", s, cmd, check=False, capture_output=True).returncode == 0


def listening(s, m):
    port = int(inbound(load(conf(m)))["bind-addr"].rsplit(":", 1)[1]) if s == SQ else 1080
    rows = out("ss", "-H", "-lunp" if s == SQ else "-ltnp", "sport", "=", ":" + str(port))
    for pid in re.findall(r"pid=(\d+)", rows):
        try:
            proc = Path("/proc") / pid
            if (proc / "exe").resolve() != B / (SQ if s == SQ else "warp"):
                continue
            args = (proc / "cmdline").read_bytes().split(b"\0")
            if (str(conf(m)) if s == SQ else "127.0.0.1:1080").encode() in args:
                return int(pid)
        except OSError:
            continue
    return 0


def ready(s, m):
    for _ in range(12):
        time.sleep(0.5)
        if rc(s, "status") and listening(s, m):
            return True
    return False


def proxy():
    return out(
        "curl",
        "--noproxy",
        "",
        "-fsS",
        "--max-time",
        "10",
        "--proxy",
        "socks5h://127.0.0.1:1080",
        "https://ipv4.icanhazip.com",
    )


def check_proxy():
    import ipaddress

    try:
        return str(ipaddress.ip_address(proxy()))
    except (ValueError, subprocess.SubprocessError):
        require(False, "WARP SOCKS 请求失败", 4)


def owns(txt, s):
    """判断一段脚本是否属于本项目（含 e73d870 旧版写法）。"""
    if MANAGED in txt:
        return True
    if s == SQ:
        # 新版管理器 / 旧版 daemon 均引用 shadowquic 二进制或本项目路径
        return (
            ("/usr/local/bin/shadowquic" in txt or "/etc/shadowquic" in txt)
            and ("switch-quic" in txt or "quic-manager" in txt or "shadowquic-daemon.sh" in txt
                 or "-c /etc/shadowquic" in txt)
        )
    # WARP：新版引用 warp-alpine-warp-go.py；旧版引用 /opt/warp-go、warp -ip、ShadowQuic 面板
    marks = ("warp-alpine-warp-go.py", "warp-keepalive.sh", "-ip", "warpctl",
             "warp-manager", "/opt/warp-go", "/etc/shadowquic")
    return any(m in txt for m in marks) and ("warp" in txt or "shadowquic" in txt)


def adopt(s, root, svc, plus):
    """接管手动安装/旧版残留。只认能证明属于本项目的文件，其余一律拒绝。"""
    known = {B / SQ: SQ_SHA, B / "warp": WARP_SHA}
    if svc.exists():
        txt = svc.read_text(errors="ignore")
        require(
            MANAGED in txt or 'command="/usr/local/bin/shadowquic-daemon.sh"' in txt,
            f"服务文件 {svc} 不属于本项目，拒绝接管",
            6,
        )
    if root.exists():
        require(root.is_dir(), f"{root} 不是目录", 6)
        if s == SQ:
            known_files = {conf(m).name for m in MODES} | {"last-mode"}
        else:
            known_files = {"reg.json", "warp.log", MARK}
        for item in root.iterdir():
            # 放行：已知配置、隐藏文件、以及本项目自己产生的备份后缀
            ok = (
                item.name in known_files
                or item.name.startswith(("bak", "."))
                or item.name.endswith((".save", ".bak", ".old"))
                or ".save" in item.name
                or ".bak" in item.name
            )
            require(ok, f"{root} 含未知文件 {item.name}，不属于本项目，拒绝接管", 6)
    for path, sha in known.items():
        if path.exists():
            if digest(path) == sha:
                continue
            ver = ""
            try:
                ver = out(str(path), "-V").strip()
            except Exception:
                pass
            want = os.getenv("SHADOWQUIC_VERSION", "0.4.15") if path.name == SQ else "warp v1"
            msg = (
                str(path) + " 已存在但不是本项目版本（" + (ver or "无法识别") + "，期望 " + want + "）\n"
                "  → 升级安装：mv " + str(path) + " " + str(path) + ".old-$(date +%s) 后重跑本脚本\n"
                "  → 或指定版本：SHADOWQUIC_VERSION=... SHADOWQUIC_SHA256=... sh 本脚本 quic"
            )
            require(False, msg, 6)
    for name in (["shadowquic-daemon.sh", "quic-manager", "switch-quic"] if s == SQ
                 else ["warpctl", "warp-manager", "warp-keepalive.sh"]):
        path = B / name
        if path.exists():
            txt = path.read_text(errors="ignore")
            require(
                MANAGED in txt or owns(txt, s),
                f"{path} 不属于本项目，拒绝接管",
                6,
            )
    stamp = time.strftime("%Y%m%d%H%M%S")
    saved = D / ("adopt-" + s + "-" + stamp)
    saved.mkdir(parents=True, mode=0o700, exist_ok=True)
    names = (["shadowquic-daemon.sh", "quic-manager", "switch-quic"] if s == SQ
             else ["warpctl", "warp-manager", "warp-keepalive.sh"])
    for path in [root, svc] + list(plus) + [B / n for n in names]:
        if path.is_file():
            shutil.copy2(path, saved / path.name)
    if root.exists() and any(root.iterdir()):
        shutil.copytree(root, saved / root.name, dirs_exist_ok=True)
    if not root.exists():
        root.mkdir(parents=True, mode=0o700)
    atomic(root / MARK, MANAGED + "\n")
    print(f"[i] 已接管手动安装残留（{s}），原文件备份于 {saved}", file=sys.stderr)


def guard(s, install=False):
    root = Q if s == SQ else W
    svc = I / s
    mark = root / MARK
    legacy = (
        s == SQ
        and svc.is_file()
        and 'command="/usr/local/bin/shadowquic-daemon.sh"' in svc.read_text()
    )
    plus = (
        [B / SQ, B / "shadowquic-daemon.sh", B / "quic-manager", B / "switch-quic"]
        if s == SQ
        else [B / "warp", B / "warp-manager", B / "warpctl", B / "warp-keepalive.sh"]
    )
    for p in [root, mark, svc, L / ("warp-alpine-" + s), *plus]:
        require(not p.is_symlink(), "拒绝符号链接 " + str(p), 6)
    plus.extend([B / ("warp-alpine-" + s + ".py"), L / ("warp-alpine-" + s)])
    if s == WG:
        plus.append(B / "warp-alpine-daemon.sh")
    for path in plus:
        require(not path.is_symlink(), "拒绝符号链接 " + str(path), 6)
    if not mark.is_file():
        if not install:
            require(False, f"{s} 缺少归属标记，拒绝修改；参见 README 的迁移说明", 6)
        # 全新安装：目标路径必须干净
        if not root.exists() and not any(p.exists() for p in [svc, *plus]):
            return
        # 自动接管：只认本项目已知摘要/标记的残留，其余仍然拒绝
        adopt(s, root, svc, plus)
    if svc.exists():
        require(MANAGED in svc.read_text() or legacy, "服务文件不属于本项目", 6)
    if s == SQ:
        for p in [Q / "last-mode", *(conf(m) for m in MODES)]:
            require(not p.is_symlink(), "配置路径为符号链接", 6)


def transact(s, changes, target=None, enable=False):
    guard(s, enable)
    old = mode() if s == SQ else "direct"
    dest = target or old
    require(dest in MODES, "非法模式", 2)
    if s == SQ:
        require(conf(dest).exists() or conf(dest) in changes, "缺少目标配置", 3)
        if conf(dest) not in changes:
            load(conf(dest))
        if dest != "direct":
            check_proxy()
    category = "upgrade" if enable else "config"
    group = D / category
    group.mkdir(exist_ok=True)
    snap = Path(tempfile.mkdtemp(prefix=s + "-", dir=group))
    prior = {}
    fresh_root = Q if s == SQ else W
    made_root = not fresh_root.exists()
    for n, p in enumerate(changes):
        require(not p.is_symlink(), "拒绝符号链接 " + str(p), 6)
        bak = snap / str(n)
        prior[p] = None
        if p.exists():
            shutil.copy2(p, bak)
            require(digest(bak) == digest(p), "备份校验失败")
            prior[p] = bak
    atomic(
        snap / "index.json", json.dumps({str(p): b.name if b else None for p, b in prior.items()})
    )
    running = (I / s).exists() and rc(s, "status")
    enabled = (Path("/etc/runlevels/default") / s).is_symlink()
    if running:
        require(rc(s, "stop"), "旧服务无法停止", 4)
    try:
        if made_root:
            fresh_root.mkdir(parents=True, mode=0o700)
        for p, (data, perm) in changes.items():
            atomic(p, data, perm)
            if isinstance(data, Path):
                require(digest(p) == digest(data), "落盘校验失败", 5)
        if s == SQ and enable:
            require(
                out(B / SQ, "-V").split()[-1]
                == os.getenv("SHADOWQUIC_VERSION", "0.4.15").removeprefix("v"),
                "版本回读不符",
                5,
            )
        require(rc(s, "start") and ready(s, dest), f"{s} 启动或监听验证失败", 4)
        if s == WG:
            print("SOCKS HTTP 出口:", check_proxy())
        if enable and not enabled:
            run("rc-update", "add", s, "default")
    except BaseException:
        rc(s, "stop")
        if enable and not enabled:
            run("rc-update", "del", s, "default", check=False, capture_output=True)
        for p, b in prior.items():
            if b:
                atomic(p, b, b.stat().st_mode & 0o777)
            else:
                p.unlink(missing_ok=True)
        if made_root and fresh_root.exists() and not any(fresh_root.iterdir()):
            fresh_root.rmdir()
        if running:
            require(rc(s, "start") and ready(s, old), "旧服务恢复失败，备份 " + str(snap), 4)
        print("已恢复事务前的文件与启停状态；备份:", snap, file=sys.stderr)
        raise
    print("已验证", s, dest if s == SQ else "127.0.0.1:1080")
    if not prior:
        (snap / "index.json").unlink()
        snap.rmdir()
    for d in sorted(group.glob(s + "-*"), key=lambda x: x.stat().st_mtime_ns, reverse=True)[3:]:
        if (d / "index.json").is_file():
            shutil.rmtree(d)


def service(s):
    if s == SQ:
        daemon = B / "shadowquic-daemon.sh"
        script = """#!/bin/sh
set -eu
umask 077
m=$(cat /etc/shadowquic/last-mode)
case "$m" in direct|socks|hybrid) ;; *) exit 3;; esac
exec /usr/local/bin/shadowquic -c "/etc/shadowquic/server-$m.yaml" >>"/var/log/shadowquic-$m.log" 2>&1
"""
        logs = " ".join("/var/log/shadowquic-" + m + ".log" for m in MODES)
    else:
        daemon = B / "warp-alpine-daemon.sh"
        script = """#!/bin/sh
set -eu
umask 077
cd /opt/warp-go
ip=4
if curl -6fsS --max-time 4 https://ipv6.icanhazip.com -o /dev/null; then ip=6; fi
exec /usr/local/bin/warp -ip "$ip" -l 127.0.0.1:1080 >>/opt/warp-go/warp.log 2>&1
"""
        logs = "/opt/warp-go/warp.log"
    unit = f"""#!/sbin/openrc-run
{MANAGED}
supervisor=supervise-daemon
command="{daemon}"
respawn_delay=5
respawn_max=0
depend() {{
    use net
    {'after warp-go' if s==SQ else ':'}
}}
"""
    rotation = (
        MANAGED
        + "\n"
        + logs
        + """ {
    size 5M
    rotate 3
    compress
    copytruncate
    missingok
    notifempty
}
"""
    )
    return {
        daemon: (script, 0o755),
        I / s: (unit, 0o755),
        L / ("warp-alpine-" + s): (rotation, 0o644),
    }


def wrapper(s, action):
    return (
        "#!/bin/sh\n"
        + MANAGED
        + "\nexec /usr/bin/python3 -I /usr/local/bin/warp-alpine-"
        + s
        + ".py "
        + action
        + ' "$@"\n'
    )


def install(s, tmp):
    root = Q if s == SQ else W
    guard(s, True)
    changes = binary(s, tmp)
    changes.update(service(s))
    changes[root / MARK] = (MANAGED + "\n", 0o600)
    changes[B / ("warp-alpine-" + s + ".py")] = (Path(__file__), 0o700)
    first = s == SQ and not any(conf(m).exists() for m in MODES)
    if s == SQ:
        changes.update(configs())
        commands = {"quic-manager": "menu", "switch-quic": "switch"}
    else:
        commands = {"warpctl": "warpctl", "warp-manager": "panel"}
        if not (W / "reg.json").exists():
            exe = changes[B / "warp"][0] if B / "warp" in changes else B / "warp"
            run(exe, "-reg", cwd=tmp, capture_output=True, timeout=90)
            reg = tmp / "reg.json"
            require(reg.exists() and json.loads(reg.read_text()).get("id"), "WARP 注册失败")
            changes[W / "reg.json"] = (reg, 0o600)
    if s == WG and (W / "reg.json").exists():
        require(
            not (W / "reg.json").is_symlink()
            and json.loads((W / "reg.json").read_text()).get("id"),
            "注册文件无效",
            3,
        )
    for cmd, action in commands.items():
        changes[B / cmd] = (wrapper(s, action), 0o755)
    transact(s, changes, enable=True)
    if first:
        print(
            "凭据已保存于 /etc/shadowquic/server-direct.yaml（600）。本机 root 可用 switch-quic credentials 查看。"
        )
    if not rc("crond", "status"):
        print("提示：crond 未运行；请安排定时执行 logrotate。")


def status(s, full=False):
    m = mode() if s == SQ else "direct"
    pid = listening(s, m) if rc(s, "status") else 0
    print(
        s,
        "模式: " + m if s == SQ else "SOCKS5 127.0.0.1:1080",
        "PID: " + str(pid) if pid else "停止或未就绪",
    )
    if not full:
        return
    require(pid, "未通过服务与监听检查", 4)
    print(out("ps", "-p", pid, "-o", "pid,rss,%cpu,etime,comm"))
    print("文件系统可用 MiB:", shutil.disk_usage("/").free // 1048576)
    if s == SQ:
        print(out(B / SQ, "-V"))
        for x in MODES:
            load(conf(x))
        print("三份 YAML 基础结构正常；当前日志级别", load(conf(m)).get("log-level", "info"))
        if m == "hybrid":
            print("UDP 经 VPS 直连，不经 WARP")
    if s == WG or m != "direct":
        print("SOCKS HTTPS 出口:", check_proxy())


def remove(services):
    for s in services:
        guard(s)
    for s in services:
        if rc(s, "status"):
            require(rc(s, "stop"), "停止失败", 4)
        if (Path("/etc/runlevels/default") / s).is_symlink():
            run("rc-update", "del", s, "default")
        names = (
            [SQ, "switch-quic", "quic-manager"] if s == SQ else ["warp", "warpctl", "warp-manager"]
        )
        for p in [*service(s), B / ("warp-alpine-" + s + ".py"), *(B / n for n in names)]:
            p.unlink(missing_ok=True)
        print(s, "已卸载，保留配置、标记、日志、备份及可选 sing-box 模块")


def menu(panel=False):
    opts = {
        "1": ["switch-quic", "direct"],
        "2": ["switch-quic", "socks"],
        "3": ["switch-quic", "restart"],
        "4": ["switch-quic", "stop"],
        "5": ["switch-quic", "log"],
        "6": ["switch-quic", "edit"],
        "7": ["switch-quic", "passwd"],
        "8": ["switch-quic", "hybrid"],
        "9": ["switch-quic", "health"],
        "p": ["switch-quic", "profile"],
        "l": ["switch-quic", "level"],
    }
    if panel:
        opts.update(
            {
                "w": ["warpctl", "health"],
                "r": ["warpctl", "restart"],
                "a": ["sb-on"],
                "b": ["sb-off"],
            }
        )
    while True:
        print(
            "1 直连 | 2 SOCKS | 3 重启 | 4 停止 | 5 日志 | 6 编辑当前配置 | 7 统一改密\n8 混合(TCP WARP / UDP VPS) | 9 健康 | p 档位 | l 日志等级 | 0 退出"
        )
        if panel:
            print("w WARP 健康 | r WARP 重启 | a/b sing-box 接入/断开 WARP")
        k = input("> ").strip()
        if k == "0":
            return
        if k not in opts:
            continue
        cmd = opts[k][:]
        if k in ("p", "l"):
            cmd.append(input("small/balanced/fast: " if k == "p" else "warn/info/debug/error: "))
        if (B / cmd[0]).exists():
            run(B / cmd[0], *cmd[1:], check=False, timeout=None)
        else:
            print("未安装该模块")


def manage(s, args):
    cmd = args[0] if args else "status"
    if cmd in ("status", "st", "health"):
        return status(s, cmd == "health")
    guard(s)
    if cmd == "log":
        return run(
            "tail",
            "-n",
            "40",
            ("/var/log/shadowquic-" + mode() + ".log") if s == SQ else W / "warp.log",
        )
    if cmd == "stop":
        require(rc(s, "stop") and not rc(s, "status"), "停止失败", 4)
        return
    if s == WG:
        if cmd == "ip":
            print(check_proxy())
            return
        require(
            cmd in ("restart", "re", "start"), "warpctl status|start|stop|restart|log|health|ip", 2
        )
        require(
            rc(s, "start" if cmd == "start" else "restart") and ready(s, "direct"), "WARP 未就绪", 4
        )
        print(check_proxy())
        return
    if cmd == "credentials":
        require(sys.stdout.isatty(), "仅交互终端可查看", 2)
        for user in inbound(load(conf(mode())))["users"]:
            print(repr(user["username"]), repr(user["password"]))
        return
    if cmd in MODES:
        if cmd == "hybrid":
            print("注意：UDP 使用 VPS 出口，只有 TCP 走 WARP。")
        return transact(s, {Q / "last-mode": (cmd + "\n", 0o600)}, cmd)
    if cmd in ("restart", "start"):
        return transact(s, {})
    if cmd == "passwd":
        require(sys.stdin.isatty(), "请在终端交互改密", 2)
        name = input("新用户名: ").strip()
        pw = getpass.getpass("新密码（至少 16 字符）: ")
        require(pw == getpass.getpass("重复密码: "), "密码不一致", 2)
        value = (name, pw)
    elif cmd in ("profile", "level") and len(args) == 2:
        value = args[1]
    elif cmd == "edit":
        p = conf(mode())
        with tempfile.TemporaryDirectory(dir=D) as tmp:
            f = Path(tmp) / p.name
            shutil.copyfile(p, f)
            run("nano", f, timeout=None)
            load(f)
            return transact(s, {p: (f, 0o600)})
    else:
        require(
            False,
            "switch-quic direct|socks|hybrid|start|stop|restart|status|log|health|passwd|credentials|profile|level|edit",
            2,
        )
    return transact(s, update(cmd, value))


def migrate():
    # One explicit migration, only from the exact e73d870 cron installation.
    expected = {
        "warp": WARP_SHA,
        "warp-keepalive.sh": "c93e3db93b8bee7a77ab528125c05faeb5adabda6d6d8d116f1e04205d88b2d0",
        "warpctl": "640797bbc2fe11eadd961db6816c6fb8fc08f5ba0bf3939aadeaf42bf6cb1521",
        "warp-manager": "414250ca668308ea589e97b2b28aa11c0bf5ff462168a61514a02e95f5128453",
    }
    require(
        not (I / WG).exists()
        and not (W / MARK).exists()
        and not W.is_symlink()
        and (W / "reg.json").is_file(),
        "仅适用原版 cron WARP",
        6,
    )
    for name, sha in expected.items():
        path = B / name
        require(
            path.is_file() and not path.is_symlink() and digest(path) == sha,
            "旧文件不匹配 " + name,
            6,
        )
    entry = "* * * * * /usr/local/bin/warp-keepalive.sh >/dev/null 2>&1"
    old = run("crontab", "-l", capture_output=True).stdout
    require(old.splitlines().count(entry) == 1, "未找到唯一原版 cron 条目", 6)
    saved = D / ("legacy-" + str(time.time_ns()))
    saved.mkdir(mode=0o700)
    for name in expected:
        shutil.copy2(B / name, saved / name)
    atomic(saved / "crontab", old)
    # Require a maintenance stop by the owner; never kill an unclaimed process.
    require(
        not out("ss", "-H", "-ltn", "sport", "=", ":1080"),
        "请先在维护窗口停止原版 WARP，再立即重试",
        6,
    )
    new = "".join(line for line in old.splitlines(True) if line.rstrip("\n") != entry)
    run("crontab", "-", input=new)
    try:
        require(
            not out("ss", "-H", "-ltn", "sport", "=", ":1080"),
            "旧版 WARP 已自动恢复，请重新安排维护",
            6,
        )
        atomic(W / MARK, MANAGED + "\n")
        with tempfile.TemporaryDirectory(dir=D) as tmp:
            install(WG, Path(tmp))
    except BaseException:
        (W / MARK).unlink(missing_ok=True)
        run("crontab", "-", input=old)
        raise
    (B / "warp-keepalive.sh").unlink(missing_ok=True)
    print("已迁移，旧文件备份：", saved)


def main(action, *args):
    require(os.geteuid() == 0, "需要 root")
    os.umask(0o077)
    os.environ["PATH"] = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    if action in ("menu", "panel"):
        return menu(action == "panel")
    D.mkdir(parents=True, exist_ok=True)
    D.chmod(0o700)
    with (D / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if action == "migrate-warp":
            return migrate()
        if action in ("switch", "warpctl"):
            return manage(SQ if action == "switch" else WG, args)
        if action in ("remove", "uninstall"):
            chosen = [s for s, r in [(SQ, Q), (WG, W)] if r.exists() or (I / s).exists()]
            return remove(chosen)
        services = {"all": [WG, SQ], "warp": [WG], "quic": [SQ]}[action]
        for s in services:
            guard(s, True)
        with tempfile.TemporaryDirectory(dir=D) as tmp:
            for s in services:
                install(s, Path(tmp))


if __name__ == "__main__":
    try:
        main(*sys.argv[1:])
    except yaml.YAMLError:
        sys.exit("YAML 解析失败，请检查格式")
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as e:
        sys.exit("操作失败: " + str(e))
WARP_PY
python3 -I "$TMPDIR/manager.py" "$ACTION"
case "$ACTION" in remove|uninstall) exit 0;; esac
setup_sb_switches() {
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


if [ "$ACTION" = all ]; then
    setup_sb_switches
    setup_singbox_commands
fi
echo "[OK] $ACTION 安装和服务检查完成"
