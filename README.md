<div align="center">

<a id="top"></a>

<h1>🚀 warp-go + ShadowQuic + sing-box</h1>

<p><b>Alpine Linux x86_64 上的 WARP、ShadowQuic 与 sing-box 一键部署管理脚本</b></p>

<p>一套装完 · OpenRC 自启 · 崩溃保活 · 命令行 + 交互面板双管理</p>

[![Platform](https://img.shields.io/badge/platform-Alpine%20x86__64-0d597f?style=for-the-badge&logo=alpine-linux)](#install)
[![WARP](https://img.shields.io/badge/egress-Cloudflare%20WARP-f38020?style=for-the-badge)](https://www.cloudflare.com/products/warp/)
[![ShadowQuic](https://img.shields.io/badge/QUIC-ShadowQuic-8a2be2?style=for-the-badge)](https://github.com/spongebob888/shadowquic)
[![License](https://img.shields.io/badge/license-MIT-blue?style=for-the-badge)](LICENSE)

[安装](#install) · [迁移](#migration) · [管理](#manage) · [退出码6](#exit6) · [档位](#profiles) · [验收](#test) · [回滚](#rollback) · [完整上手](#offline)

</div>

<a id="install"></a>
## ⚡ 30 秒上手

适用 Alpine Linux x86_64 + OpenRC，需 root、可用 APK 软件源和 GitHub 下载通路。先下载并审阅所选分支的 [单文件安装器](install-warp-alpine.sh)，保存到 `/root`。已装旧版请先读迁移说明。

```sh
cd /root && sh install-warp-alpine.sh all
switch-quic credentials  # 仅在可信本机终端显示随机凭据，勿截图或贴入日志
switch-quic health
warpctl health
```

| 参数 | 行为 |
|---|---|
| 默认、`install`、`all` | 先 WARP，后 ShadowQUIC，并写入可选 sing-box 管理命令 |
| `warp` | 仅 WARP，SOCKS5 仅回环 `127.0.0.1:1080` |
| `quic` | 仅 ShadowQUIC，默认 `[::]:1443` UDP、direct；按需设置防火墙 |
| `migrate-warp` | 显式迁移原版 cron WARP，非通用接管工具 |
| `remove`、`uninstall` | 停止并移除受管理的 WARP、ShadowQUIC 程序和服务；保留配置、标记、备份、日志及可选模块 |

安装器自动安装 Python 3、PyYAML、OpenRC、iproute2、procps、logrotate 等依赖。Python 用于安装和管理，不常驻转发。小内存机器请预留安装、备份与启动时的峰值空间。服务由 OpenRC supervise-daemon 管理。

<a id="migration"></a>
## 从 e73d870 迁移

1. 在维护窗口备份 `/opt/warp-go`、`/etc/shadowquic`、服务文件和 root crontab。以下操作会重启服务，建议保留独立管理连接。
2. 旧版 WARP 用 cron 保活，没有独立归属标记。确认旧进程归自己管理，正常停止后，在下次定时任务前执行 `sh /root/install-warp-alpine.sh migrate-warp`。脚本核对原版程序和三个脚本的 SHA-256、唯一 cron 条目、注册文件及端口状态。只移除原版保活行，其他任务保留。未通过时请人工核实，不要盲目补标记。旧版备份在 `/var/lib/warp-alpine/legacy-*`。
3. 只有 ShadowQUIC 时直接用 `quic`；两个模块都需要时在 WARP 迁移后执行 `all`。已有目录必须有 `.managed-by-warp-go`，已有 OpenRC 文件也须能识别。**不要覆盖其他项目的服务。**
4. 已有 YAML 不会自动套新档位。缺失模板从当前或剩余模板继承入站、用户等，按标准出站重建；自定义 Lua/复杂拓扑需人工处理。缺 `last-mode` 时优先使用仍存在的模板。检查旧版默认密码，运行 `switch-quic passwd` 统一更新。多用户或启用 user-store 的配置请人工管理。

<a id="exit6"></a>
## 🚧 报错「缺少归属标记，拒绝修改」

```
错误: shadowquic 缺少归属标记，拒绝修改；参见 README 的迁移说明
```

这是**保护性拦截**（退出码 6），不是装坏了。脚本只接管自己创建的服务：只有 `<配置目录>/.managed-by-warp-go` 存在，或者目录根本不存在（全新安装）时才继续。目的就是不去覆盖 suoha-plus 等其他项目的同名目录。

### 先分辨三种情况

```sh
# 1) 标记在不在
ls -l /etc/shadowquic/.managed-by-warp-go /opt/warp-go/.managed-by-warp-go 2>&1

# 2) 目录里有没有东西
ls -la /etc/shadowquic/ 2>&1
ls -la /opt/warp-go/ 2>&1

# 3) 服务文件在不在、是不是本项目的
ls -l /etc/init.d/shadowquic /etc/init.d/warp-go 2>&1
```

| 情况 | 特征 | 处理 |
|---|---|---|
| A 占位残留 | 目录在但基本是空的，没有标记 | 备份后清掉目录再装 |
| B 本项目旧版残留 | 目录有配置但丢标记，服务文件里有 `managed: warp-alpine-v3` 或 `shadowquic-daemon.sh` | 补标记后重跑 |
| C 真·别的项目 | 目录里有别人的 YAML/服务，或你确实在用另一个脚本 | 别动，换目录或人工合并 |
| D 原版 cron WARP | 有 `/opt/warp-go/reg.json`，但无 `/etc/init.d/warp-go`，`warp-keepalive.sh` 存在 | 走 `migrate-warp` |

### 情况 A：目录只是空壳/残留

```sh
# 先备份（万一里面有你没注意到的东西）
mkdir -p /root/bak-$(date +%s) && cp -a /etc/shadowquic /root/bak-*/ 2>/dev/null
tar czf /root/bak-shadowquic-$(date +%s).tar.gz /etc/shadowquic 2>/dev/null

# 确认确实只是空壳后再删
rm -rf /etc/shadowquic
cd /root && sh install-warp-alpine.sh quic
```

`/opt/warp-go` 同理：`rm -rf /opt/warp-go` 后跑 `sh install-warp-alpine.sh warp`。

### 情况 B：本项目残留，只丢了标记

确认服务文件确实是本项目的（`grep -q 'managed: warp-alpine-v3' /etc/init.d/shadowquic && echo 我方`），再补标记：

```sh
touch /etc/shadowquic/.managed-by-warp-go
chmod 600 /etc/shadowquic/.managed-by-warp-go
cd /root && sh install-warp-alpine.sh quic
```

`/opt/warp-go/.managed-by-warp-go` 同理。**只在你确认归属后才补，不要为了跳过报错盲 touch**。

### 情况 D：原版 cron WARP

```sh
cd /root && sh install-warp-alpine.sh migrate-warp
```

它要求：`/opt/warp-go/reg.json` 存在、`/etc/init.d/warp-go` 不存在、四个旧文件 sha256 完全匹配 e73d870、crontab 里唯一一条 `warp-keepalive.sh` 任务、且 1080 端口已停。任一不满足就会拒绝，此时按提示人工核实。

### 顺带提醒

- `quic` 报错不影响已装好的 WARP，`all` 里也不会因此回滚 WARP。
- 报错前已执行过 `apk add`，依赖已就位，修好归属后重跑会跳过这部分。
- 全程不要用 `pkill -9` + `rm -rf` 组合清服务；停服务用 `rc-service shadowquic stop`。

<a id="manage"></a>
## 🧰 管理命令

| 模式 | TCP | UDP |
|---|---|---|
| `switch-quic direct` | VPS | VPS |
| `switch-quic socks` | 本机 WARP SOCKS | 旧版 SOCKS UDP 中继，可能直出或失败 |
| `switch-quic hybrid` | 本机 WARP SOCKS | **VPS 直连**，不使用 SOCKS 中继 |

**hybrid 不是全流量 WARP**。客户端到服务端的 QUIC 传输和服务端转发的 UDP 不是同一概念。需要 TCP/UDP 同一出口时，不要选混合模式。后两种模式在切换前通过本机 SOCKS 请求外部 IPv4 回显服务；回显站不可达也会阻止切换。hybrid 依赖带 Lua plugin 的内核。

```sh
quic-manager                         # 交互菜单，调用同一套管理逻辑
warp-manager                         # 总面板
switch-quic status                    # 当前模式、监听进程
switch-quic health                    # RSS、CPU、可用磁盘、版本、模板基础检查
switch-quic log                       # 当前模式日志
switch-quic level info                # warn / info / debug / error
switch-quic level warn                # 排障后恢复
switch-quic edit                      # 仅编辑当前模板的临时副本
switch-quic passwd                    # 交互改三份单用户模板，密码至少 16 字符
switch-quic restart                   # 另有 start / stop
warpctl health                        # 另有 status / start / stop / restart / ip / log
```

配置位于 `/etc/shadowquic/server-{direct,socks,hybrid}.yaml`，`last-mode` 选择当前模式。统一修改会重新序列化 YAML，注释可能丢失；切换、编辑、改密、改档和改日志都会启动或重启服务。模板初建权限 600。新装默认 warn，日志在 `/var/log/shadowquic-<模式>.log` 与 `/opt/warp-go/warp.log`。logrotate 在检查时超过 5 MiB 才轮转，压缩保留 3 份，并非硬性容量上限；确认 crond 和 periodic 调度有效。

<a id="offline"></a>
## 🚀 完整上手（从下载到能上网）

一次跑通只需 3 步：**拷脚本 → 跑安装 → 拿参数填客户端**。下面按新手顺序排，每步都能直接粘。

### 第 1 步：把安装器拷到 VPS

有 SSH 就直接下，没 curl 用 wget（Alpine 自带 wget 要先 `apk add wget` 也可以）：

```sh
cd /root
wget -O install-warp-alpine.sh \
  https://raw.githubusercontent.com/zhangweixy666/warp-/main/install-warp-alpine.sh
chmod +x install-warp-alpine.sh
sh -n install-warp-alpine.sh    # 语法自检，无输出即正常
```

没有 SSH、只在网页后台上操作？把仓库里 `install-warp-alpine.sh` 的内容全选复制，粘到 VPS 的 `nano /root/install-warp-alpine.sh` 里保存即可，效果一样。

### 第 2 步：执行安装

```sh
cd /root && sh install-warp-alpine.sh all
```

- `all` = 先装 WARP 再装 ShadowQuic（推荐）
- `quic` = 只装 ShadowQuic
- `warp` = 只装 WARP

前置条件：Alpine Linux **x86_64** + root + 能连 APK 源 + 能连 GitHub。脚本会自己 `apk add` 依赖、生成配置、注册 OpenRC 服务、设开机自启。全程无交互，跑完看最后几行。

### 第 3 步：拿服务端参数

```sh
switch-quic credentials     # 输出 用户名 和 密码（随机生成）
switch-quic status          # 确认 1443/UDP 监听中
warpctl ip                  # 若装了 WARP，看出口 IP
```

拿到的参数固定为：

| 项 | 值 |
|---|---|
| 地址 | `<你的VPS公网IP>:1443` |
| 传输 | UDP（QUIC，不是 TCP） |
| 用户名/密码 | `switch-quic credentials` 输出 |
| SNI / server-name | `www.bing.com` |
| alpn | `h3` |

防火墙记得放 **UDP 1443**：

```sh
# Alpine 本机没 ufw 时，云厂商安全组里放行 UDP 1443 即可
iptables -A INPUT -p udp --dport 1443 -j ACCEPT
```

### 第 4 步：客户端怎么填

电脑端（Linux/macOS/Windows）：从 [shadowquic releases](https://github.com/spongebob888/shadowquic/releases/tag/v0.4.15) 下对应架构包，写 `client.yaml`：

```yaml
inbounds:
- tag: socks-in
  type: socks
  bind-addr: "127.0.0.1:1080"
outbounds:
- tag: proxy
  type: shadowquic
  addr: "<VPS公网IP>:1443"
  username: "<switch-quic credentials 的用户名>"
  password: "<switch-quic credentials 的密码>"
  server-name: "www.bing.com"     # 必须和服务端 jls-upstream 一致
  alpn: ["h3"]
  initial-mtu: 1300
  congestion-control: bbr
  zero-rtt: true
  over-stream: false
router:
  default-outbound: proxy
log-level: info
```

```sh
shadowquic -c client.yaml
# 验证：另开一个终端
curl --socks5-hostname 127.0.0.1:1080 https://ipinfo.io/ip
```

安卓手机：下有 `aarch64-android` 或 `armv7-android` 资产，把同样的 YAML 推送到手机（`adb push client.yaml /sdcard/`），`shadowquic -c /sdcard/client.yaml` 跑起来，手机代理设 `127.0.0.1:1080`。

### 第 5 步：装完必做的两项验收

```sh
switch-quic health      # RSS、CPU、磁盘、版本、模板检查
switch-quic log         # 有报错就看这里
```

客户端侧 `curl --socks5-hostname` 能回 IP，就说明链路通了。回不来按下面顺：

| 现象 | 先查这个 |
|---|---|
| 客户端连不上 | UDP 1443 是否放行（云安全组+系统防火墙都要） |
| 握手失败 | `server-name` 是否 `www.bing.com`，`alpn` 是否 `h3` |
| 认证失败 | 用户名密码是否 `switch-quic credentials` 原样拷的 |
| 通了但没流量 | `switch-quic status` 看模式，`direct` 才是 VPS 直出 |
| 想全流量走 WARP | `switch-quic socks`，再 `switch-quic health` 验出口 |

### 常用管理命令

```sh
switch-quic status|health|log|restart|stop|start
switch-quic credentials|passwd
switch-quic direct|socks|hybrid
switch-quic profile small|balanced|fast
quic-manager              # 交互菜单
warpctl status|health|ip|restart|log
```

下载遇阻、GitHub 直连不通的补充手段见 **[OFFLINE-DOWNLOAD.md](OFFLINE-DOWNLOAD.md)**（wget 断点续传、代理、中转机）。

<a id="profiles"></a>
## 传输档位

`SQ_PROFILE=small sh /root/install-warp-alpine.sh quic` 仅影响首次生成。已安装用 `switch-quic profile balanced`，可切回 `small`。

| 档位 | 双向 / 单向流数 | 单流接收 | 连接接收 | 连接发送 |
|---|---:|---:|---:|---:|
| small（默认） | 400 / 400 | 1.5 MiB | 6 MiB | 8 MiB |
| balanced | 500 / 500 | 2 MiB | 8 MiB | 12 MiB |
| fast | 1000 / 1000 | 4 MiB | 16 MiB | 24 MiB |

这是候选档位，不是性能承诺。接收窗口按连接限制在途数据，**不等于进程内存硬顶**。保留 BBR、0-RTT、GSO、MTU 探测、起始 1400 / 下限 1280。IPv6 链路 MTU 与 QUIC UDP 载荷不同；`blackhole-detection: false` 关闭黑洞后的 MTU 重置，阈值 20 仍影响检测和冷却。参考 [官方配置](https://spongebob888.github.io/shadowquic/0.4.15/configuration/) 和 [传输参数](https://github.com/spongebob888/shadowquic/blob/v0.4.15/document/transport-limits.md)。

<a id="rollback"></a>
## 版本与回滚

- 默认固定 [ShadowQUIC 0.4.15](https://github.com/spongebob888/shadowquic/releases/tag/v0.4.15) x86_64 musl 和 [warp v1](https://github.com/zhangweixy666/warp-/releases/tag/v1)，对照脚本内置 SHA-256。其他不低于 0.4.15 的 0.4.x 必须同时指定 `SHADOWQUIC_VERSION` 与可信的 `SHADOWQUIC_SHA256`。`SHADOWQUIC_FORCE=1` 强制重新下载。已有定制版本请先核对，默认版本可能更低。
- 配置或升级按服务独立提交。备份目录 `/var/lib/warp-alpine/{config,upgrade}/`，每类每服务成功后保留最近 3 组。`index.json` 映射原路径到备份编号，null 表示此前不存在。备份含敏感信息，仅限 root。
- 启动失败时尝试恢复改动文件、模式和旧运行状态；回滚失败按提示检查备份。**不是整机事务**：`all` 中 WARP 成功后，ShadowQUIC 失败不会撤回 WARP；系统包、外部注册和可选 sing-box 不在回滚范围内。
- 启动检查验证服务、对应进程和端口；健康命令不代表真实客户端握手或所有站点可达。修改前保留独立备份。退出码 2 参数、3 部分配置检查、4 服务、5 摘要或版本、6 归属，其余错误非零。

<a id="test"></a>
## 回归与验收

```sh
sh -n install-warp-alpine.sh
python3 tests/test.py
# 本地另备已验证的、与当前 CPU 匹配的 0.4.15 二进制后：
SQ_TEST_BIN=/path/to/shadowquic python3 tests/test.py
```

[Actions 工作流](.github/workflows/alpine.yml) 在 Alpine 容器运行，含回环端口、模拟 SOCKS 出口和 UDP 回显。没有指定内核时跳过两项内核测试。模拟回滚不替代 OpenRC 真机验收：请在一次性 VPS 上验证全新安装、重启自启、模式往返、停服、异常恢复、日志轮转及真实出口。历史 0.4.10 的 122 MB VPS 结果见 [旧记录](https://github.com/zhangweixy666/warp-/blob/e73d870/README.md)，不是本版性能数据。

### sing-box（可选模块）

安装程序与管理器（**不自动创建节点**）：

```bash
sh /root/install-warp-alpine.sh singbox-install
```

```bash
singbox-manager vless-ws    # 创建第一个节点（交互式 VLESS + WebSocket）
singbox-manager             # 打开完整菜单
singbox-status              # 状态
singbox-restart             # 重启
sing-box check -c /etc/sing-box/config.json   # 校验配置
tail -n 100 /var/log/sing-box/sing-box.log    # 日志
```

**出站快捷开关**

```bash
sb-on          # 开
sb-off         # 关
sb-restart     # 重启
```

等价写法：`sh /root/install-warp-alpine.sh sb-on`

> 📌 `sb-on` / `sb-off` 只重启 sing-box，**不会**重启 ShadowQuic。
> 📌 管理器脚本来自 [`-singbox1.3.x-vless-anytls`](https://github.com/zhangweixy666/-singbox1.3.x-vless-anytls)，默认跟随其 `main` 最新版；要钉死版本用 `SINGBOX_MANAGER_REF=<commit|tag|branch>`。

**支持的节点类型**：VLESS + Reality、AnyTLS、TUIC、Hysteria2、VLESS + WebSocket、VMess + WebSocket、自签证书 / Cloudflare ACME 证书。

> ⚠️ 默认测试配置是 VLESS + WebSocket **无 TLS**，只适合验证流程，不建议直接当生产公网节点。正式部署请用 Reality、TLS 或反代，并设置强认证参数。

**备份与恢复**

```bash
singbox-backup      # 备份 /etc/sing-box/
singbox-restore     # 从备份恢复
```

> `singbox-remove` 会**保留** `/etc/sing-box/` 下的配置、证书和备份，方便后续恢复。

---

## 📜 更新记录

- 第三轮：安装校验、模式回滚、OpenRC、hybrid、传输档位、健康检查与回归测试。
- [二轮及更早记录](https://github.com/zhangweixy666/warp-/blob/e73d870/README.md)。

## 📦 源码与构建

`warp-go-src-20260726-fixed.tar.gz` 是 `warp` 可执行文件的完整 Go 源码归档：

| 文件 | 说明 |
|:---|:---|
| `main.go`、`tunnel/`、`registration/` | MASQUE 隧道与 WARP 注册实现 |
| `docs/warp-masque-reverse-engineering.md` | 协议逆向分析文档 |
| `LICENSE` | MIT 许可证全文 |
| `UPSTREAM-NOTES.md` | 第三方依赖与许可证声明 |

自行构建：

```bash
tar xzf warp-go-src-20260726-fixed.tar.gz
cd warp-go
go build -trimpath -ldflags='-s -w' -o warp .
```

预编译二进制通过 [GitHub Releases](https://github.com/zhangweixy666/warp-/releases) 分发。仅复用本项目管理且摘要匹配的已安装二进制。

---

## 🔗 相关项目

| 项目 | 定位 |
|:---|:---|
| [**suoha-plus**](https://github.com/zhangweixy666/suoha-plus) | Xray 多模式节点一键管理（Reality / Cloudflare Tunnel / ShadowQuic），Debian · Ubuntu · Alpine 通用 |
| [**-singbox1.3.x-vless-anytls**](https://github.com/zhangweixy666/-singbox1.3.x-vless-anytls) | sing-box 六协议 + Cloudflare Tunnel 管理，本项目的可选模块上游 |
| [**dns-setup**](https://github.com/zhangweixy666/dns-setup) | VPS DNS 自动配置，AKDNS 测速 + 六层 DHCP 防覆盖 |

---

## 🙏 致谢与许可

- [Cloudflare WARP](https://www.cloudflare.com/products/warp/)
- [sing-box](https://github.com/SagerNet/sing-box)
- [ShadowQuic](https://github.com/spongebob888/shadowquic)
- [edgetunnel](https://github.com/cmliu/edgetunnel)

**许可**：MIT（© 2026 zhangweixy666）

- 本项目是对 Cloudflare WARP MASQUE 协议的独立逆向实现，**不包含** Cloudflare 官方源代码或二进制
- Go 依赖各自保留上游许可证（`quic-go`、`qpack` 为 MIT；`golang.org/x/*` 为 BSD-3-Clause），清单见源码包内 `UPSTREAM-NOTES.md`
- 运行时下载的第三方组件（ShadowQuic、sing-box、cloudflared）分别受其自身许可证约束

> ⚠️ **免责声明**：本项目仅供学习、研究和个人测试使用。请遵守所在地法律法规及云服务商条款，只在你拥有或获授权管理的服务器上使用。

<div align="center">

**[⬆ 回到顶部](#top)**

Made with 🚀 by [zhangweixy666](https://github.com/zhangweixy666)
