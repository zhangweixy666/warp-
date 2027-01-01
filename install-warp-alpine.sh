#!/bin/sh
set -eu
# 注意：不使用 pipefail。Alpine ash/busybox 支持 pipefail，
# 它会让命令替换中的管道失败直接触发 set -e 退出，
# 导致版本兜底、下载失败提示等容错分支永远执行不到。

# ==========================================
# warp-go + shadowquic 一键部署
# 仅支持 Alpine Linux x86_64
#
# 模式：
#   all            正常安装 / 升级
#   force | force-warp | force-quic: reset selected module configuration
# ==========================================

if [ ! -f /etc/alpine-release ]; then
    echo "[错误] 仅支持 Alpine Linux"; exit 1
fi

ARCH=$(uname -m)
if [ "$ARCH" != "x86_64" ] && [ "$ARCH" != "amd64" ]; then
    echo "[错误] 仅支持 x86_64 架构"; exit 1
fi
echo "[✓] 系统: Alpine Linux x86_64"

ORIG_ARGC="$#"
SQ_TARGET_VER="${2:-}"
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
    remove|uninstall) ;;
    force|force-warp|force-quic) ;;
    *) echo '用法: all|warp|quic [版本号]|force|force-warp|force-quic|remove|singbox-install' >&2; exit 2 ;;
esac
[ "$(id -u)" = 0 ] || { echo '需要 root' >&2; exit 1; }
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
umask 077
if [ "$ACTION" != remove ] && [ "$ACTION" != uninstall ]; then
    set -- python3 py3-yaml curl ca-certificates iproute2 procps logrotate nano bash jq dialog openrc
    apk add --no-cache "$@" || { sleep 2; apk add --no-cache "$@"; }
fi
TMPDIR=$(mktemp -d /tmp/warp-alpine.XXXXXXXX)
trap 'rm -rf "$TMPDIR"' EXIT
trap 'exit 1' INT TERM HUP
cat > "$TMPDIR/manager.py" <<'WARP_PY'
# Managed Alpine deployment. Invoked by the bootstrap and installed commands.
import copy, fcntl, getpass, hashlib, json, os, re, secrets, shutil, subprocess, sys, tempfile, time
from pathlib import Path
import urllib.request, urllib.error, urllib.parse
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
SQ_DEFAULT = "0.5.2"
SQ_SHA = "9424d07784f1595bf7c702b505fc6485e7c5453a62d38ea0ad3d89dc48cf97be"
ASSET = "shadowquic-x86_64-linux-musl"
SQ_MIN = (0, 4, 15)
FEC_MIN = (0, 5, 0)
SHADOWQUIC_PINS = {"0.4.15": "394decdc83e8f681ad2a30d158383381a34341cfa58d6b165f760a1385eb3630"}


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


class _HttpsOnlyRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if urllib.parse.urlsplit(newurl).scheme != "https":
            raise urllib.error.URLError("拒绝非 HTTPS 重定向")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def _github_json(url):
    req = urllib.request.Request(url, headers={"Accept": "application/vnd.github+json", "User-Agent": "warp-alpine"})
    try:
        opener = urllib.request.build_opener(_HttpsOnlyRedirect())
        with opener.open(req, timeout=20) as response:
            raw = response.read(4 * 1024 * 1024 + 1)
        require(len(raw) <= 4 * 1024 * 1024, "上游响应过大", 5)
        data = json.loads(raw)
    except (OSError, ValueError) as exc:
        require(False, "无法查询 ShadowQuic 版本信息: " + str(exc), 5)
    require(isinstance(data, dict), "上游返回格式异常", 5)
    return data


def _release_asset_sha(data):
    assets = data.get("assets")
    asset = next((item for item in assets if isinstance(item, dict) and item.get("name") == ASSET), None) if isinstance(assets, list) else None
    require(asset is not None, "该版本缺少 " + ASSET + " 安装包", 5)
    sha = str(asset.get("digest", ""))
    require(re.fullmatch(r"sha256:[a-f0-9]{64}", sha), "上游未提供可信 SHA-256", 5)
    return sha.removeprefix("sha256:")


def norm_sq_ver(value):
    tag = str(value or "").strip()
    if tag.startswith("v"):
        tag = tag[1:]
    vt = ver_tuple(tag)
    require(vt is not None and vt >= SQ_MIN, "ShadowQuic 版本需 >= 0.4.15，格式如 0.4.15 或 0.5.2", 2)
    return tag


def latest_shadowquic():
    """Read latest release (>= 0.4.15, no upper bound) and official musl digest."""
    data = _github_json("https://api.github.com/repos/spongebob888/shadowquic/releases/latest")
    tag = str(data.get("tag_name", "")).removeprefix("v")
    vt = ver_tuple(tag)
    require(vt is not None and vt >= SQ_MIN, "最新版低于最低支持版本 0.4.15 或版本格式异常", 5)
    return tag, _release_asset_sha(data)


def sq_release_sha(tag):
    """Fetch official musl asset SHA-256 for an explicit version (e.g. 0.4.15, 0.5.2)."""
    data = _github_json(f"https://api.github.com/repos/spongebob888/shadowquic/releases/tags/v{tag}")
    require(str(data.get("tag_name", "")).removeprefix("v") == tag, "上游版本标签与请求不一致", 5)
    return _release_asset_sha(data)


def sq_release_sha_for(tag, auto=False):
    explicit_sha = "" if auto else os.getenv("SHADOWQUIC_SHA256", "")
    if explicit_sha:
        require(re.fullmatch("[a-f0-9]{64}", explicit_sha), "SHADOWQUIC_SHA256 格式无效", 5)
        return explicit_sha
    return SQ_SHA if tag == SQ_DEFAULT else (SHADOWQUIC_PINS[tag] if tag in SHADOWQUIC_PINS else sq_release_sha(tag))


def current_shadowquic():
    exe = B / SQ
    if not exe.is_file() or not os.access(exe, os.X_OK):
        return None
    r = run(exe, "-V", check=False, capture_output=True, timeout=15)
    parts = (r.stdout or "").split()
    return parts[-1] if r.returncode == 0 and parts else None


def ver_tuple(tag):
    m = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", str(tag or ""))
    return tuple(int(x) for x in m.groups()) if m else None


def keep_installed_sq(installed):
    os.environ["SHADOWQUIC_VERSION"] = installed
    os.environ.pop("SHADOWQUIC_SHA256", None)
    return {}


def sq_binary_plan(s, tmp, reset):
    if s != SQ:
        return binary(s, tmp, reset)
    explicit = bool(os.getenv("SHADOWQUIC_VERSION") or os.getenv("SHADOWQUIC_SHA256") or reset or os.getenv("SHADOWQUIC_FORCE") == "1")
    if explicit:
        tag = norm_sq_ver(os.getenv("SHADOWQUIC_VERSION", SQ_DEFAULT))
        os.environ["SHADOWQUIC_VERSION"] = tag
        return binary(s, tmp, reset)
    installed = current_shadowquic()
    if installed is None:
        tag = os.getenv("SHADOWQUIC_VERSION", SQ_DEFAULT).removeprefix("v")
        os.environ["SHADOWQUIC_VERSION"] = tag
        return binary(s, tmp, reset)
    try:
        tag, sha = latest_shadowquic()
    except SystemExit:
        if ver_tuple(installed):
            print(f"提示：暂时无法查询上游最新版，保留当前已安装的 ShadowQuic {installed}")
            return keep_installed_sq(installed)
        raise
    iv, lv = ver_tuple(installed), ver_tuple(tag)
    if iv is not None and iv >= lv:
        if iv > lv:
            print(f"当前 ShadowQuic {installed} 高于上游最新版 {tag}，保留当前版本不降级")
        return keep_installed_sq(installed)
    print(f"日常覆盖更新：ShadowQuic {installed} -> {tag}")
    os.environ["SHADOWQUIC_VERSION"] = tag
    os.environ["SHADOWQUIC_SHA256"] = sha
    return binary(s, tmp, False)


def update_shadowquic(target=None):
    if target in (None, "", "latest"):
        tag, sha = latest_shadowquic()
    else:
        tag = norm_sq_ver(target)
        sha = sq_release_sha_for(tag, auto=True)
    current = current_shadowquic()
    iv, tv = ver_tuple(current), ver_tuple(tag)
    kind = "升级到" if (iv and tv > iv) else ("降级到" if (iv and tv < iv) else "切换/安装到")
    print("当前版本:", current or "未安装")
    print(f"目标版本: {tag}（{kind} {tag}，保留现有配置与凭据）")
    if current == tag and os.getenv("SHADOWQUIC_FORCE") != "1":
        print("已经是该版本，无需更改；如需强制重装请设 SHADOWQUIC_FORCE=1")
        return
    restore_fec = fec_capable(tag) and not fec_capable(current or "") and bool(_read_fec_state().get("inbound"))
    os.environ["SHADOWQUIC_VERSION"] = tag
    os.environ["SHADOWQUIC_SHA256"] = sha
    if restore_fec:
        os.environ["SHADOWQUIC_RESTORE_FEC"] = "1"
    try:
        with tempfile.TemporaryDirectory(dir=D) as tmp:
            plan = prepare(SQ, Path(tmp), False)
            check_space({SQ: plan})
            install(SQ, Path(tmp), plan, None)
    finally:
        os.environ.pop("SHADOWQUIC_VERSION", None)
        os.environ.pop("SHADOWQUIC_SHA256", None)
        os.environ.pop("SHADOWQUIC_RESTORE_FEC", None)


def check_shadowquic_update():
    tag, _ = latest_shadowquic()
    current = current_shadowquic()
    print("当前版本:", current or "未安装")
    print("最新版:", tag)
    print("状态:", "已是最新版" if current == tag else ("有可用更新" if current else "尚未安装"))
    print("指定版本升级/降级: switch-quic update <版本号>（最低 0.4.15，如 0.4.15、0.5.2）")


def release(service):
    if service == WG:
        p = B / "warp"
        sha = WARP_SHA
        url = "https://github.com/zhangweixy666/warp-/releases/download/v1/warp"
    else:
        p = B / SQ
        tag = norm_sq_ver(os.getenv("SHADOWQUIC_VERSION", SQ_DEFAULT))
        url = f"https://github.com/spongebob888/shadowquic/releases/download/v{tag}/{ASSET}"
        sha = sq_release_sha_for(tag)
    return p, sha, url


def binary(service, tmp, reset=False):
    p, sha, url = release(service)
    if service == SQ:
        tag = url.split('/')[-2].removeprefix('v')
    if (
        not reset and p.is_file()
        and digest(p) == sha
        and os.access(p, os.X_OK)
        and not (service == SQ and os.getenv("SHADOWQUIC_FORCE") == "1")
    ):
        return {}
    target = tmp / p.name
    try:
        fetch(url, target, sha)
    except subprocess.SubprocessError:
        require(False, '下载失败，未替换程序', 5)
    target.chmod(0o755)
    if service == SQ:
        require(out(target, "-V").split()[-1:] == [tag], "下载版本不匹配", 5)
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
        "fec": default_fec(),
    }
    profile(ib, os.getenv("SQ_PROFILE", "small"))
    return {"inbounds": [ib], "log-level": "warn"}


def inbound(c):
    require(isinstance(c, dict), "配置为空或不是映射", 3)
    a = c.get("inbounds", [])
    require(
        isinstance(a, list) and len(a) == 1 and isinstance(a[0], dict)
        and a[0].get("type") == "shadowquic" and isinstance(a[0].get("users"), list)
        and a[0]["users"] and all(isinstance(u, dict) and u.get("username") and u.get("password") for u in a[0]["users"])
        and isinstance(a[0].get("bind-addr"), str) and ":" in a[0]["bind-addr"]
        and a[0]["bind-addr"].rsplit(":", 1)[1].isdigit()
        and 0 < int(a[0]["bind-addr"].rsplit(":", 1)[1]) <= 65535,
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
    changes = {}
    if not (Q / "last-mode").exists():
        changes[Q / "last-mode"] = (m + "\n", 0o600)
    replacement = None
    for i in MODES:
        c = copy.deepcopy(existing[i]) if i in existing else routed(base, i)
        ib = inbound(c)
        fec_dirty = False
        if not fec_capable(target_sq_version()) and "fec" in ib:
            st = _read_fec_state()
            st["inbound"] = ib.pop("fec")
            st["mode"] = mode()
            changes[_fec_state_path()] = (json.dumps(st) + "\n", 0o600)
            fec_dirty = True
        elif fec_capable(target_sq_version()) and "fec" not in ib and os.getenv("SHADOWQUIC_RESTORE_FEC") == "1":
            st = _read_fec_state()
            ib["fec"] = st.get("inbound") or default_fec()
            changes[_fec_state_path()] = ("{}\n", 0o600)
            fec_dirty = True
        if any(u.get("password") == "changeme" for u in ib["users"]):
            require(len(ib["users"]) == 1 and not ib.get("user-store") and ib["users"][0].get("username") == "user1",
                    "非标准配置含默认密码，请先修改", 3)
            if replacement is None:
                replacement = {"username": "u" + secrets.token_hex(4), "password": secrets.token_urlsafe(24)}
            ib["users"][0].update(replacement)
            changes[conf(i)] = (encode(c), 0o600)
        elif fec_dirty or i not in existing:
            changes[conf(i)] = (encode(c), 0o600)
        elif conf(i).stat().st_mode & 0o077:
            changes[conf(i)] = (conf(i).read_bytes(), 0o600)
    if replacement:
        print("检测到旧版默认凭据；安装成功后请用 switch-quic credentials 查看新凭据并更新客户端。")
    return changes


def default_fec():
    return {
        "tx": {"enable": True, "adaptive": True},
        "rx": {"enable": True, "adaptive": True},
    }


def fec_capable(tag):
    vt = ver_tuple(tag)
    return vt is not None and vt >= FEC_MIN


def _fec_state_path():
    return D / "fec-state.json"


def _read_fec_state():
    try:
        st = json.loads(_fec_state_path().read_text())
        return st if isinstance(st, dict) else {}
    except (OSError, ValueError):
        return {}


def _state_change(st):
    return {_fec_state_path(): (json.dumps(st) + "\n", 0o600)}


def target_sq_version():
    tag = os.getenv("SHADOWQUIC_VERSION")
    if tag:
        return tag
    return current_shadowquic() or SQ_DEFAULT


def update(kind, value):
    tag = target_sq_version()
    if kind == "fec":
        require(value in ("on", "off"), "用法: switch-quic fec on|off", 2)
        require(fec_capable(tag), f"当前 ShadowQuic {tag} 不支持 FEC（需 >= 0.5.0），请先升级", 2)
    state_changes = {}
    docs = {conf(m): load(conf(m)) for m in MODES}
    for c in docs.values():
        ib = inbound(c)
        if kind == "fec":
            if value == "on":
                st = _read_fec_state()
                ib["fec"] = st.get("inbound") or ib.get("fec") or default_fec()
                state_changes = _state_change({})
            else:
                if "fec" in ib:
                    st = _read_fec_state()
                    st["inbound"] = ib.pop("fec")
                    st["mode"] = mode()
                    state_changes = _state_change(st)
            continue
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
    out_changes = {p: (encode(c), 0o600) for p, c in docs.items()}
    out_changes.update(state_changes)
    return out_changes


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
    for _ in range(40):
        time.sleep(0.5)
        if rc(s, "status") and listening(s, m):
            return True
    return False


def proxy(url="https://ipv4.icanhazip.com"):
    return out(
        "curl",
        "--noproxy",
        "",
        "-fsS",
        "--max-time",
        "10",
        "--proxy",
        "socks5h://127.0.0.1:1080",
        url,
    )


def check_proxy():
    import ipaddress

    for url in ("https://ipv4.icanhazip.com", "https://api.ipify.org"):
        try:
            return str(ipaddress.IPv4Address(proxy(url)))
        except (ValueError, subprocess.SubprocessError):
            continue
    require(False, "WARP SOCKS 请求失败（两个 IPv4 回显站均不可用）", 4)


LEGACY = {'warp-keepalive.sh': 'c93e3db93b8bee7a77ab528125c05faeb5adabda6d6d8d116f1e04205d88b2d0',
    'shadowquic': 'f73fceabe32b37882493ac19623d4b5474dba09b6a89dcd1beeb5ee31be1f3d3',
    'shadowquic-daemon.sh': 'f478d65d8951de507c4428cfda1b41d1072ebcf0e51c19ec088cb8215f40184c',
    'switch-quic': '7a70b549a859806962588f647d21bce5171260b4c8230c71aca1397c68d29668',
    'warpctl': '640797bbc2fe11eadd961db6816c6fb8fc08f5ba0bf3939aadeaf42bf6cb1521',
    'warp-manager': '414250ca668308ea589e97b2b28aa11c0bf5ff462168a61514a02e95f5128453',
    'quic-manager': 'e3949b011b5f81b0244bb7e36d88314d55bf3a5c5b08fa82d9306e40de627a9a'}
SQ_OLD = "498c1b935c61a1e9c44f593c530bf8a666b9290598eb35202c5ab45760181b46"  # upstream v0.4.12 x86_64 musl


def module_files(s):
    if s == SQ:
        return Q, SQ, {'quic-manager': 'menu', 'switch-quic': 'switch'}
    require(s == WG, '未知服务', 2)
    return W, 'warp', {'warpctl': 'warpctl', 'warp-manager': 'panel'}


def guard(s, install=False):
    """Read-only, scoped to one service. No marker or backup before commit."""
    root, program, commands = module_files(s)
    mark = root / MARK
    exe = B / program
    names = [*commands] + (['warp-keepalive.sh'] if s == WG else [])
    generated = service(s)
    manager = B / ("warp-alpine-" + s + ".py")
    others = [*generated, manager, *(B / n for n in names)]
    require(not root.is_symlink() and (not root.exists() or root.is_dir()), f"目录异常 {root}", 6)
    data = [Q / "last-mode", *(conf(m) for m in MODES)] if s == SQ else [W / "reg.json", W / "warp.log"]
    for p in [mark, exe, *others, *data]:
        require(not p.is_symlink() and (not p.exists() or p.is_file()), f"拒绝链接或非常规文件 {p}", 6)
    # Current-version overwrite policy: keep path-type safety checks above, but do not
    # require ownership markers or whitelist historic binary hashes.
    return False


def snapshot(s, changes, enable):
    category = "upgrade" if enable else "config"
    group = D / category
    require(not group.is_symlink(), "备份目录为链接", 6)
    group.mkdir(exist_ok=True)
    snap = Path(tempfile.mkdtemp(prefix=s + "-", dir=group))
    prior = {}
    for n, p in enumerate(changes):
        require(not p.is_symlink(), "拒绝符号链接 " + str(p), 6)
        bak = snap / str(n)
        prior[p] = None
        if p.exists():
            shutil.copy2(p, bak)
            require(digest(bak) == digest(p), "备份校验失败", 8)
            prior[p] = bak
    atomic(
        snap / "index.json", json.dumps({str(p): b.name if b else None for p, b in prior.items()})
    )
    return snap, prior


def backup(s, changes, enable):
    try:
        return snapshot(s, changes, enable)
    except OSError as e:
        require(False, f'{s} 备份失败，未停止服务: {e}', 8)


def transact(s, changes, target=None, enable=False, saved=None):
    guard(s, enable)
    old = mode() if s == SQ else 'direct'
    dest = target or old
    require(dest in MODES, '非法模式', 2)
    if s == SQ:
        require(conf(dest).exists() or conf(dest) in changes, '缺少目标配置', 3)
        if conf(dest) not in changes:
            load(conf(dest))
        if dest != 'direct':
            check_proxy()
    snap, prior = saved or backup(s, changes, enable)
    group = snap.parent
    fresh_root = module_files(s)[0]
    made_root = not fresh_root.exists()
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
                == norm_sq_ver(target_sq_version()),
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
            require(rc(s, "start") and ready(s, old), "旧服务恢复失败，备份 " + str(snap), 8)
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


def prepare(s, tmp, reset=False):
    root, _, commands = module_files(s)
    guard(s, True)
    port = 1080 if s == WG else 1443
    active_port = port
    if s == SQ:
        active = conf(mode())
        active = active if active.exists() else next((conf(m) for m in MODES if conf(m).exists()), None)
        if active:
            active_port = int(inbound(load(active))['bind-addr'].rsplit(':', 1)[1])
        if not reset:
            port = active_port
    if port != active_port or not (I / s).exists() or not rc(s, 'status'):
        probe = "-lun" if s == SQ else "-ltn"
        require(not out("ss", "-H", probe, "sport", "=", ":" + str(port)),
                f"{s} 端口 {port} 被非本服务进程占用，请确认并正常停止原进程后重试", 4)
    changes = sq_binary_plan(s, tmp, reset)
    changes.update(service(s))
    changes[root / MARK] = (MANAGED + "\n", 0o600)
    changes[B / ("warp-alpine-" + s + ".py")] = (Path(__file__), 0o700)
    first = s == SQ and not any(conf(m).exists() for m in MODES)
    if s == SQ:
        if reset:
            base = fresh()
            changes.update({conf(m): (encode(routed(base, m)), 0o600) for m in MODES})
            changes[Q / 'last-mode'] = ('direct\n', 0o600)
        else:
            changes.update(configs())
    else:
        renew = reset and os.getenv('WARP_FORCE_KEEP_REG') != '1'
        if renew or not (W / "reg.json").exists():
            exe = changes[B / "warp"][0] if B / "warp" in changes else B / "warp"
            run(exe, "-reg", cwd=tmp, capture_output=True, timeout=90)
            reg = tmp / "reg.json"
            require(reg.exists() and json.loads(reg.read_text()).get("id"), "WARP 注册失败")
            changes[W / "reg.json"] = (reg, 0o600)
    if s == WG and (W / 'reg.json') not in changes and (W / "reg.json").exists():
        require(
            not (W / "reg.json").is_symlink()
            and json.loads((W / "reg.json").read_text()).get("id"),
            "注册文件无效",
            3,
        )
    for cmd, action in commands.items():
        changes[B / cmd] = (wrapper(s, action), 0o755)
    return changes, first or (s == SQ and reset)


def install(s, tmp, prepared=None, saved=None):
    changes, first = prepared if prepared is not None else prepare(s, tmp)
    transact(s, changes, target='direct' if first and s == SQ and saved else None, enable=True, saved=saved)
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
    print('本机服务/进程/监听:', '正常' if pid else '异常')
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
        try:
            print('外部 HTTPS 请求正常，出口:', check_proxy())
        except SystemExit:
            print('部分异常：本机监听正常，外部请求失败，请分别检查代理和回显站。', file=sys.stderr)
            raise
    else:
        print('外部请求：直连模式，未测试')


def remove(services):
    for s in services:
        guard(s)
    for s in services:
        if rc(s, "status"):
            require(rc(s, "stop"), "停止失败", 4)
        if (Path("/etc/runlevels/default") / s).is_symlink():
            run("rc-update", "del", s, "default")
        _, program, commands = module_files(s)
        names = [program, *commands]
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
        "v": ["switch-quic", "check-update"],
        "u": ["switch-quic", "update"],
        "f": ["switch-quic", "fec"],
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
        for line in (
            "1 直连", "2 SOCKS", "3 重启", "4 停止", "5 日志", "6 编辑当前配置",
            "7 统一改密", "8 混合（TCP WARP / UDP VPS）", "9 健康", "p 档位",
            "l 日志等级", "f FEC 开关（on/off）", "v 检查 ShadowQuic 最新版", "u 升级/降级 ShadowQuic（填版本号）", "0 退出"
        ):
            print(line)
        if panel:
            for line in ("w WARP 健康", "r WARP 重启", "a sing-box 接入 WARP", "b sing-box 断开 WARP"):
                print(line)
        k = input("> ").strip()
        if k == "0":
            return
        if k not in opts:
            continue
        cmd = opts[k][:]
        if k in ("p", "l"):
            cmd.append(input("small/balanced/fast: " if k == "p" else "warn/info/debug/error: "))
        elif k == "f":
            cmd.append(input("FEC on/off: "))
        elif k == "u":
            ver = input("版本号（直接回车=最新版，最低 0.4.15，如 0.5.2 或 0.4.15）: ").strip()
            if ver:
                cmd.append(ver)
        if (B / cmd[0]).exists():
            run(B / cmd[0], *cmd[1:], check=False, timeout=None)
        else:
            print("未安装该模块")


def manage(s, args):
    cmd = args[0] if args else "status"
    if cmd in ("status", "st", "health"):
        return status(s, cmd == "health")
    if s == SQ and cmd in ("check-update", "update"):
        # main() already holds the exclusive D/lock for this invocation.
        guard(s)
        if cmd == "check-update":
            return check_shadowquic_update()
        require(len(args) <= 2, "用法: switch-quic update [版本号]（留空为最新版，最低 0.4.15）", 2)
        return update_shadowquic(args[1] if len(args) == 2 else None)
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
    if s == SQ and cmd == "fec":
        require(len(args) == 2 and args[1] in ("on", "off"), "用法: switch-quic fec on|off", 2)
        return transact(s, update("fec", args[1]))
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
            "switch-quic direct|socks|hybrid|start|stop|restart|status|log|health|passwd|credentials|profile|level|edit|check-update|update [版本号]|fec on|off",
            2,
        )
    return transact(s, update(cmd, value))



def check_space(plans):
    # Downloaded candidates already occupy D. Count backups and destination writes per device.
    needs = {}
    def reserve(p, n):
        while not p.exists():
            p = p.parent
        item = needs.setdefault(p.stat().st_dev, [p, 4 * 1024**2])
        item[1] += n + 4096
    for changes, _ in plans.values():
        for p, (value, _) in changes.items():
            if p.exists():
                reserve(D, p.stat().st_size)
            reserve(p.parent, value.stat().st_size if isinstance(value, Path) else
                    len(value.encode() if isinstance(value, str) else value))
    for p, needed in needs.values():
        require(shutil.disk_usage(p).free >= needed, f'空间不足: {p} 预估需 {needed} 字节', 8)



def main(action, *args):
    require(os.geteuid() == 0, "需要 root")
    os.umask(0o077)
    os.environ["PATH"] = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    if action in ("menu", "panel"):
        return menu(action == "panel")
    if action in ('switch', 'warpctl') and (not args or args[0] in ('status', 'st', 'health')):
        return manage(SQ if action == 'switch' else WG, args)
    require(not D.is_symlink() and not (D / "lock").is_symlink(), "状态目录或锁文件为链接", 6)
    D.mkdir(parents=True, exist_ok=True)
    D.chmod(0o700)
    with (D / "lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            require(False, '已有管理任务执行中，请稍后重试', 7)
        if action in ("switch", "warpctl"):
            return manage(SQ if action == "switch" else WG, args)
        if action in ("remove", "uninstall"):
            chosen = [s for s, r in [(SQ, Q), (WG, W)] if r.exists() or (I / s).exists()]
            return remove(chosen)
        reset_actions = {'force': 'all', 'force-warp': 'warp', 'force-quic': 'quic'}
        reset = action in reset_actions
        action = reset_actions.get(action, action)
        require(len(args) <= 1 or action not in ("quic", "all"), "版本号参数仅用于 quic", 2)
        if args and action in ("quic", "all"):
            require(action == "quic", "all 动作不支持位置版本参数，请用 SHADOWQUIC_VERSION 环境变量", 2)
            os.environ["SHADOWQUIC_VERSION"] = norm_sq_ver(args[0])
        services = {"all": [WG, SQ], "warp": [WG], "quic": [SQ]}[action]
        for s in services:
            guard(s, True)
        with tempfile.TemporaryDirectory(dir=D) as tmp:
            # Validate QUIC first, before requesting a new external WARP registration.
            plans = {s: prepare(s, Path(tmp), reset) for s in reversed(services)}
            check_space(plans)
            saved = {s: backup(s, plans[s][0], True) for s in services} if reset else {}
            for s in services:
                install(s, Path(tmp), plans[s], saved.get(s))


if __name__ == "__main__":
    try:
        main(*sys.argv[1:])
    except (yaml.YAMLError, json.JSONDecodeError):
        print('配置解析失败，请检查格式', file=sys.stderr)
        sys.exit(3)
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as e:
        sys.exit("操作失败: " + str(e))
WARP_PY
if [ "$ACTION" != remove ] && [ "$ACTION" != uninstall ] && command -v crontab >/dev/null 2>&1; then
    if crontab -l > "$TMPDIR/crontab.old" 2>/dev/null; then
        awk '/^[[:space:]]*#/ || !/warp-keepalive\.sh/' "$TMPDIR/crontab.old" > "$TMPDIR/crontab.new"
        if ! cmp -s "$TMPDIR/crontab.old" "$TMPDIR/crontab.new"; then
            crontab "$TMPDIR/crontab.new" || { echo "[错误] 无法清理旧版 warp-keepalive.sh 的 crontab 行" >&2; exit 6; }
            echo "[✓] 已移除旧版 warp-keepalive.sh 的 crontab 残留任务"
        fi
    fi
fi
if [ "$ORIG_ARGC" -ge 2 ] && [ -n "$SQ_TARGET_VER" ]; then
    python3 -I "$TMPDIR/manager.py" "$ACTION" "$SQ_TARGET_VER"
else
    python3 -I "$TMPDIR/manager.py" "$ACTION"
fi
case "$ACTION" in remove|uninstall) exit 0;; esac
setup_sb_switches() {
    # sing-box 开关脚本
    cat > "$TMPDIR/optional/sb-on" << 'SBON'
#!/bin/sh
# managed: warp-alpine-v3
exec /usr/bin/python3 -I /usr/local/bin/warp-alpine-sb.py on
SBON

    cat > "$TMPDIR/optional/sb-off" << 'SBOFF'
#!/bin/sh
# managed: warp-alpine-v3
exec /usr/bin/python3 -I /usr/local/bin/warp-alpine-sb.py off
SBOFF
    cat > "$TMPDIR/optional/sb-restart" << 'SBRESTART'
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


}
# ---------- 可选 sing-box 1.13.14 模块 ----------
setup_singbox_commands() {
    cat > "$TMPDIR/optional/singbox-install" << 'SBI'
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

    cat > "$TMPDIR/optional/singbox-manager" << 'SBM'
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

    cat > "$TMPDIR/optional/singbox-status" << 'SBS'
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

    cat > "$TMPDIR/optional/singbox-restart" << 'SBR'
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

    cat > "$TMPDIR/optional/singbox-backup" << 'SBB'
#!/bin/sh
# managed: warp-alpine-v3
exec /usr/bin/python3 -I /usr/local/bin/warp-alpine-sb.py backup
SBB

    cat > "$TMPDIR/optional/singbox-restore" << 'SBRST'
#!/bin/sh
# managed: warp-alpine-v3
exec /usr/bin/python3 -I /usr/local/bin/warp-alpine-sb.py restore
SBRST

    cat > "$TMPDIR/optional/singbox-warp-on" << 'SBWO'
#!/bin/sh
exec /usr/local/bin/sb-on
SBWO

    cat > "$TMPDIR/optional/singbox-warp-off" << 'SBWF'
#!/bin/sh
exec /usr/local/bin/sb-off
SBWF

    cat > "$TMPDIR/optional/singbox-remove" << 'SBRM'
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
}


if [ "$ACTION" = all ] || [ "$ACTION" = force ]; then
    mkdir "$TMPDIR/optional"
    setup_sb_switches
    setup_singbox_commands
    cat > "$TMPDIR/optional/warp-alpine-sb.py" <<'SB_PY'
# managed: warp-alpine-v3
"""Transactional helpers for the optional sing-box module."""
import copy
import fcntl
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

ROOT = Path('/etc/sing-box')
BIN = '/usr/local/bin/sing-box'
NAMES = ('config.json', 'params.env', '.warp-route.json')
WARP = dict(type='socks', tag='warp', server='127.0.0.1', server_port=1080, version='5')


def atomic(p, data):
    if data is None:
        p.unlink(missing_ok=True)
        return
    with tempfile.NamedTemporaryFile(dir=p.parent, delete=False) as f:
        tmp = Path(f.name)
        try:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
            os.replace(tmp, p)
        finally:
            tmp.unlink(missing_ok=True)


def read(directory):
    result = {}
    for name in NAMES:
        p = directory / name
        if p.is_symlink() or (p.exists() and not p.is_file()):
            raise ValueError('拒绝非常规文件: ' + name)
        result[name] = p.read_bytes() if p.exists() else None
    return result


def hashes(data):
    return {k: hashlib.sha256(v).hexdigest() if v is not None else None for k, v in data.items()}


def save(directory, data, kind):
    dest = directory / f'{kind}-{time.time_ns()}'
    dest.mkdir(mode=0o700)
    for name, value in data.items():
        atomic(dest / name, value)
    if read(dest) != data:
        raise OSError('备份回读不一致')
    atomic(dest / 'index.json', json.dumps(hashes(data)).encode())
    print('已备份:', dest)


def latest(directory):
    choices = [p for p in directory.glob('manual-*') if not p.is_symlink() and p.is_dir()]
    if not choices:
        raise ValueError('没有新版手动备份；旧备份保留，需人工核对')
    path = max(choices, key=lambda p: p.name)
    data = read(path)
    if hashes(data) != json.loads((path / 'index.json').read_bytes()):
        raise ValueError('备份校验失败')
    return data


def encode(obj):
    return (json.dumps(obj, ensure_ascii=False, indent=2) + '\n').encode()


def switch(old, cmd):
    new = dict(old)
    c = json.loads(old['config.json'])
    out = c.get('outbounds', [])
    tagged = [x for x in out if x.get('tag') == 'warp']
    route = c.get('route', {})
    state = old['.warp-route.json']
    if state is not None and (tagged != [WARP] or route.get('final') != 'warp'):
        raise ValueError('切换后配置已被外部修改，请手动核对')
    if cmd == 'on':
        if state is not None:
            return old
        if tagged or route.get('final') == 'warp':
            raise ValueError('保留已有 warp 出站；不接管旧版或外部配置')
        new['.warp-route.json'] = encode({'route': 'route' in c, 'out': 'outbounds' in c,
                                          'previous': {k: v for k, v in route.items() if k == 'final'}})
        c.setdefault('outbounds', []).append(copy.copy(WARP))
        c.setdefault('route', {})['final'] = 'warp'
    else:
        if state is None:
            if tagged or route.get('final') == 'warp':
                raise ValueError('无本项目切换记录，保留现有路由')
            return old
        meta = json.loads(state)
        out.remove(WARP)
        route.pop('final')
        route.update(meta['previous'])
        if not meta['route'] and not route:
            del c['route']
        if not meta['out'] and not out:
            del c['outbounds']
        new['.warp-route.json'] = None
    new['config.json'] = encode(c)
    return new


def rc(action):
    return subprocess.run(['rc-service', 'sing-box', action], capture_output=True, timeout=45).returncode == 0


def activate():
    if rc('restart') or rc('start'):
        time.sleep(1)
        if rc('status') and not subprocess.run(['pgrep', '-x', 'sing-box'], stdout=subprocess.DEVNULL).returncode:
            return
    raise RuntimeError('sing-box 未就绪')


def apply(cmd):
    directory = ROOT / 'backups'
    if directory.is_symlink():
        raise ValueError('拒绝链接备份目录')
    directory.mkdir(mode=0o700, exist_ok=True)
    old = read(ROOT)
    if cmd == 'restore':
        new = latest(directory)
    elif old['config.json'] is None:
        raise ValueError('缺少配置')
    elif cmd == 'backup':
        return save(directory, old, 'manual')
    else:
        new = switch(old, cmd)
        if new == old:
            print('无需切换')
            return
    with tempfile.TemporaryDirectory(dir=ROOT) as td:
        candidate = Path(td) / 'config.json'
        atomic(candidate, new['config.json'])
        subprocess.run([BIN, 'check', '-c', candidate], check=True, timeout=30)
    save(directory, old, 'before-' + cmd)
    running = rc('status')
    try:
        for k in NAMES:
            if old[k] != new[k]:
                atomic(ROOT / k, new[k])
        activate()
    except BaseException:
        try:
            for k in NAMES:
                if old[k] != new[k]:
                    atomic(ROOT / k, old[k])
            if running:
                activate()
            elif rc('status') and not rc('stop'):
                raise RuntimeError('无法停止新服务')
        except Exception as e:
            raise SystemExit('恢复失败，请检查最近的 before 备份: ' + str(e)) from e
        print('已恢复原配置与运行状态', file=sys.stderr)
        raise
    print('sing-box 操作完成，服务已就绪:', cmd)


if __name__ == '__main__':
    os.umask(0o077)
    if os.geteuid() or ROOT.is_symlink() or not ROOT.is_dir() or (ROOT / '.warp.lock').is_symlink():
        sys.exit('请检查权限和 sing-box 目录')
    if sys.argv[1:] not in (['backup'], ['restore'], ['on'], ['off']):
        sys.exit(2)
    with (ROOT / '.warp.lock').open('a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            apply(sys.argv[1])
        except BlockingIOError:
            sys.exit(7)
        except (ValueError, KeyError, TypeError, OSError, RuntimeError, subprocess.SubprocessError) as e:
            sys.exit('操作失败: ' + str(e))
SB_PY
    # Publish the checked helper before any command that invokes it.
    for src in "$TMPDIR"/optional/warp-alpine-sb.py "$TMPDIR"/optional/*; do
        [ -f "$src" ] || continue
        dst=/usr/local/bin/${src##*/}
        perm=755
        case "$dst" in */warp-alpine-sb.py) perm=700;; esac
        if [ -L "$dst" ] || [ -e "$dst" ]; then
            if [ -L "$dst" ] || [ ! -f "$dst" ]; then
                echo "拒绝覆盖非常规文件: $dst" >&2
                exit 6
            fi
            if cmp -s "$src" "$dst"; then
                chmod "$perm" "$dst"
                continue
            fi
            sum=$(sha256sum "$dst")
            case "${dst##*/}:${sum%% *}" in
                sb-on:b58c840425ccbd6fd527715adbc8b36c8893a884b47d55688e83b45c769c8395) ;;
                sb-off:7f4a2c3015c4f04b58fe818a3dad34080e4fe21496fb8c8fbb7d2b8bf07b4580) ;;
                singbox-backup:a4231d986b64b94ff7b404af93f463dad38231aaafbc7cbf5265b1e80e34dbac) ;;
                singbox-restore:6efcaca739718490ec93dcad21a6cbf4992da43dd384eed02f7c584b819d290a) ;;
                warp-alpine-sb.py:*) head -1 "$dst" | grep -qx '# managed: warp-alpine-v3' || exit 6 ;;
                *) echo "[!] 保留已有可选命令，未覆盖：$dst" >&2; continue ;;
            esac
            saved=$(mktemp "$dst.before.XXXXXXXX")
            cp -p "$dst" "$saved"
            cmp -s "$dst" "$saved" || exit 8
        fi
        if [ "$perm" = 755 ]; then sh -n "$src"; else python3 -I -m py_compile "$src"; fi
        chmod "$perm" "$src"
        mv "$src" "$dst"
    done
fi
echo "[OK] $ACTION 安装和服务检查完成"
