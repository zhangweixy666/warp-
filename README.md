<div align="center">

<a id="top"></a>

<h1>🚀 warp-go + ShadowQuic + sing-box</h1>

<p><b>Alpine Linux x86_64 上的 WARP、ShadowQuic 与 sing-box 一键部署管理脚本</b></p>

<p>一套装完 · OpenRC 自启 · 崩溃保活 · 命令行 + 交互面板双管理</p>

[![Platform](https://img.shields.io/badge/platform-Alpine%20x86__64-0d597f?style=for-the-badge&logo=alpine-linux)](#install)
[![WARP](https://img.shields.io/badge/egress-Cloudflare%20WARP-f38020?style=for-the-badge)](https://www.cloudflare.com/products/warp/)
[![ShadowQuic](https://img.shields.io/badge/QUIC-ShadowQuic-8a2be2?style=for-the-badge)](https://github.com/spongebob888/shadowquic)
[![License](https://img.shields.io/badge/license-MIT-blue?style=for-the-badge)](LICENSE)

[安装](#install) · [重装](#force) · [迁移](#migration) · [管理](#manage) · [排错](#exit6) · [档位](#profiles) · [验收](#test) · [回滚](#rollback) · [客户端](#offline)

</div>

<a id="install"></a>
## ⚡ 30 秒上手

**Alpine Linux x86_64 / AMD64，已运行 OpenRC，使用 root 登录。** 需要可访问 APK 源、GitHub Releases 和 WARP 注册服务。请整行复制，不要手动下载或替换二进制。升级会重启服务，先保留独立 SSH 连接。

```sh
(set -e; cd /root; f=$(mktemp ./warp.XXXXXX); trap 'rm -f "$f"' EXIT; wget -T 30 -O "$f" https://raw.githubusercontent.com/zhangweixy666/warp-/main/install-warp-alpine.sh; echo "b4bcaba1e03b6859a68c9864da225743f841d3e4dbd07b26ebee590e27f6db03  $f" | sha256sum -c -; sh -n "$f"; mv -f "$f" install-warp-alpine.sh; sh ./install-warp-alpine.sh all)
```

这一行先下载到临时文件，校验本版 SHA-256 和 Shell 语法，再保存为 `/root/install-warp-alpine.sh` 并运行。仅装 ShadowQuic 或 WARP：把末尾 `all` 换成 `quic` 或 `warp`，**只执行一次**。若校验失败，刷新本页后重试，不要跳过校验。更多说明见 [下载排错](OFFLINE-DOWNLOAD.md)。

> **已有服务？** 日常更新用 `all` 或单独的 `warp`、`quic`。需要重新生成配置才用 [重装](#force)。遇到退出码 6，请先[核对文件归属](#exit6)。

看到 `[OK] all 安装和服务检查完成` 后，在 VPS 的交互终端执行：

```sh
warpctl health
switch-quic health
switch-quic credentials
```

`quic` 只用后两条；`warp` 只用第一条。凭据不要截图分享。旧版标准默认密码会自动更换，请同步客户端；已有非默认凭据保留。服务端验活不等于公网 UDP 已放行。[下一步：客户端配置](#offline)

| 参数 | 行为 |
|---|---|
| 默认、`install`、`all` | 先 WARP，后 ShadowQUIC，并写入可选 sing-box 管理命令 |
| `warp` | 仅 WARP，SOCKS5 仅回环 `127.0.0.1:1080` |
| `quic` | 仅 ShadowQUIC，默认 `[::]:1443` UDP、direct；按需设置防火墙 |
| `migrate-warp` | 显式迁移原版 cron WARP，非通用接管工具 |
| `force` | 依次重装 WARP、ShadowQUIC，并更新可选管理命令 |
| `force-warp` | 仅重装 WARP，默认重新注册 |
| `force-quic` | 仅重装 ShadowQUIC，生成新凭据，恢复默认端口与 direct 模式 |
| `remove`、`uninstall` | 停止并移除受管理的 WARP、ShadowQUIC 程序和服务；保留配置、标记、备份、日志及可选模块 |

安装器自动安装 Python 3、PyYAML、OpenRC、iproute2、procps、logrotate 等依赖。Python 用于安装和管理，不常驻转发。小内存机器请预留安装、备份与启动时的峰值空间。服务由 OpenRC supervise-daemon 管理。

> 已装旧版或遇到「缺少归属标记」先读 [退出码 6](#exit6)，不要直接手放二进制到 `/usr/local/bin`。

<a id="migration"></a>
## 从 e73d870 迁移

- 没有旧版 cron 保活且端口空闲，或已由本项目 OpenRC 管理：直接使用[上面的同一条命令](#install)。
- 若提示旧版 cron 保活：先独立备份配置、程序与 root 的 crontab。在维护窗口确认并正常停止自己的旧进程，再运行 `sh /root/install-warp-alpine.sh migrate-warp`。仅支持 e73d870 的四个原文件、唯一原版保活行及有效注册。需要完整套件时再执行 `sh /root/install-warp-alpine.sh all`。不要手动补标记或终止不明进程。
- 原有模板保留自定义值；缺失模板从现有配置继承入站。多用户、外部用户库或复杂路由请先人工核对。旧版 `user1/changeme` 单用户模板会改用随机凭据。

<a id="force"></a>
## 按模块重装

**先确认安装脚本是新版。** 旧版（9360682）的单模块重装会清理另一个模块。请从[上方命令](#install)获取并校验新版，在执行前把末尾的 `all` 改为目标动作，不要重复运行。

| 你的目的 | 选择 | 操作后要做什么 |
|---|---|---|
| 保留自定义配置升级 | `all`、`warp` 或 `quic` | 检查服务和当前模式 |
| 重装 WARP，保留有效注册 | `WARP_FORCE_KEEP_REG=1 sh /root/install-warp-alpine.sh force-warp` | 检查本机 SOCKS 和外部请求 |
| 重建三份 ShadowQUIC 配置 | `force-quic` | 同步客户端新凭据、端口和模式 |
| 两个模块都重装 | `force` | 分别验收两项服务，核对客户端设置 |

**执行顺序**：取得管理锁 → 检查归属与端口 → 下载并验证程序、准备新配置 → 估算剩余空间 → 备份全部选中模块的待改文件并回读 → 逐项停服、替换、启动、验活。重装 WARP 时，未指定保留或注册不存在会请求新注册。外部注册不能撤销。

- 单模块只修改选中的服务。依赖 WARP 的客户端可能在 WARP 重启期间短暂断流。
- 不整目录清空，不清理旧 cron、其他项目或日志。未识别文件和端口冲突仍可能阻断重装。旧版定时任务请走[显式迁移](#migration)。
- 旧环境变量 `WARP_FORCE` 和 `WARP_FORCE_PORT` 不再生效。不要通过重装接管其他进程。
- 同一模块的旧备份按[保留规则](#rollback)轮转。双模块重装按服务提交，后一个失败不会撤销前一个已成功的服务。

<a id="exit6"></a>
## 安装中断时怎么处理

| 提示 | 处理 |
|---|---|
| 未知 SHA-256、归属不明或链接（6） | 保留原文件，核实来源。不要先删除文件、手动补标记或跳过校验。 |
| 端口已占用（4） | 核实 TCP 1080 或配置中的 UDP 端口由谁管理；只正常停止确认属于自己的旧进程。 |
| 摘要或版本校验失败（5） | 核对下载源与版本；不要直接覆盖正在运行的程序。 |
| 配置无效（3） | 核对 YAML、last-mode、注册文件和旧账户设置。 |
| 管理锁忙（7） | 等待已有任务结束后重试，不要手动删除锁。 |
| 空间、备份或恢复异常（8） | 检查可用空间和备份目录，人工核对原服务状态。 |

安装只检查所选模块。官方 x86_64 musl 0.4.12 可按完整摘要识别并升级到默认 0.4.15；其他版本见[版本与回滚](#rollback)。无标记时识别原版脚本、标准配置及其常见备份后缀，接管前按原目录备份到 `/var/lib/warp-alpine/adopt-*`。`all` 会先准备两个模块，再按服务独立提交；不是整机回滚。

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
## 🚀 装完怎么用

已执行 `all` 或 `quic` 就不必重装。运行 `switch-quic credentials` 获取用户名和密码，不要把显示用的引号填进客户端。

以下是全新安装的默认值；升级以实际配置为准：服务端固定参数：

| 项 | 值 |
|---|---|
| 地址 | `<VPS公网IP>:1443` |
| 传输 | **UDP**（QUIC，不是 TCP） |
| 用户名/密码 | `switch-quic credentials` 输出 |
| SNI / server-name | `www.bing.com` |
| alpn | `h3` |

独立公网 IP：确认服务商安全组和主机防火墙允许入站 UDP 1443。NAT VPS：在服务商面板把**外部 UDP 端口映射到内部 UDP 1443**，客户端地址要填公网 IP 和外部端口。只映射 TCP 无效。

### 在另一台设备上配置客户端

从 [shadowquic releases](https://github.com/spongebob888/shadowquic/releases/tag/v0.4.15) 下对应架构的二进制，写 `client.yaml`：

```yaml
inbounds:
- tag: socks-in
  type: socks
  bind-addr: "127.0.0.1:1080"
outbounds:
- tag: proxy
  type: shadowquic
  addr: "<VPS公网IP>:1443"
  username: "<credentials 用户名>"
  password: "<credentials 密码>"
  server-name: "www.bing.com"     # 必须与服务端 jls-upstream 一致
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
```

保持客户端运行，在客户端设备的另一个终端验证：

```sh
curl --socks5-hostname 127.0.0.1:1080 https://ipinfo.io/ip   # 能回 IP 就是通了
```

安卓：下 `shadowquic-aarch64-android`（或 `armv7-android`），`shadowquic -c client.yaml` 后代理设 `127.0.0.1:1080`。

### 连不上按这个顺序查

| 现象 | 先看 |
|---|---|
| 连不上 | UDP 1443 是否放行（安全组 + 系统防火墙） |
| 握手失败 | `server-name` 是否 `www.bing.com`，`alpn` 是否 `h3` |
| 认证失败 | 用户名密码是否原样拷 |
| 通了没流量 | `switch-quic status` 看模式 |
| TCP 想走 WARP | 先检查 `warpctl health`，再按[模式表](#manage)选择；不要据此假设 UDP 也走 WARP。 |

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

- 默认固定 [ShadowQUIC 0.4.15](https://github.com/spongebob888/shadowquic/releases/tag/v0.4.15) x86_64 musl 和 [warp v1](https://github.com/zhangweixy666/warp-/releases/tag/v1)，对照脚本内置 SHA-256。其他不低于 0.4.15 的 0.4.x 必须同时指定 `SHADOWQUIC_VERSION` 与可信的 `SHADOWQUIC_SHA256`。`SHADOWQUIC_FORCE=1` 强制重新下载。重装定制版本要再次指定目标版本和 SHA-256；未知摘要不会被自动降级。
- 配置或升级按服务独立提交。备份目录 `/var/lib/warp-alpine/{config,upgrade}/`，每类每服务成功后保留最近 3 组。`index.json` 映射原路径到备份编号，null 表示此前不存在。备份含敏感信息，仅限 root。
- 启动失败时尝试恢复改动文件、模式和旧运行状态；回滚失败按提示检查备份。**不是整机事务**：`all` 中 WARP 成功后，ShadowQUIC 失败不会撤回 WARP；系统包、外部注册和可选 sing-box 不在回滚范围内。
- `health` 分别报告本机监听和适用时的外部 HTTPS 请求；外部失败仍返回非零，并不单独证明本机进程异常。检查结果不保证客户端握手或公网可达。
- 常见退出码：1 系统或未分类错误、2 参数、3 配置、4 服务、5 下载或校验、6 归属、7 忙、8 空间或备份恢复。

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

`all` 和 `force` 会部署管理命令。识别到与 9360682 完全一致的四个旧版切换和备份脚本时，会留副本后升级；其他不同内容的同名命令保留并提示。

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

新版 `sb-on` 保存原出口；`sb-off` 仅撤销本工具创建的出站，并恢复原有 `route.final`（包括原先未设置的情况）。已有同名外部出站或状态不一致会拒绝改写。新版切换工具要求标准 JSON。

> 📌 `sb-on` / `sb-off` 只重启 sing-box，**不会**重启 ShadowQuic。
> 📌 管理器脚本来自 [`-singbox1.3.x-vless-anytls`](https://github.com/zhangweixy666/-singbox1.3.x-vless-anytls)，默认跟随其 `main` 最新版；要钉死版本用 `SINGBOX_MANAGER_REF=<commit|tag|branch>`。

**支持的节点类型**：VLESS + Reality、AnyTLS、TUIC、Hysteria2、VLESS + WebSocket、VMess + WebSocket、自签证书 / Cloudflare ACME 证书。

> ⚠️ 默认测试配置是 VLESS + WebSocket **无 TLS**，只适合验证流程，不建议直接当生产公网节点。正式部署请用 Reality、TLS 或反代，并设置强认证参数。

**备份与恢复**

```bash
singbox-backup      # 手动快照：配置、参数文件和切换状态
singbox-restore     # 校验并恢复最新 manual-* 组，重启失败时回滚
```

备份位于 `/etc/sing-box/backups/`。恢复会还原备份时文件的存在状态；若当时没有参数文件，恢复时会移除当前参数文件，并先保留 `before-*` 快照。旧版散装备份请人工核对；新工具不会自动选用。证书不属于这三份文件。

> `singbox-remove` 会**保留** `/etc/sing-box/` 下的配置、证书和备份，方便后续恢复。

---

## 📜 更新记录

- **重装与回滚**：移除全盘清理和强制结束占用进程的分支，新增按模块预备份、锁冲突提示及空间预检。
- **可选模块**：sing-box 成组备份、恢复校验、原出口恢复、启动失败回滚。
- 下载入口统一，分模块只读预检、旧版摘要识别、无标记接管备份和重复安装测试。

- 第三轮：安装校验、模式回滚、OpenRC、hybrid、传输档位、健康检查与回归测试。
- [二轮及更早记录](https://github.com/zhangweixy666/warp-/blob/e73d870/README.md)。

## 📦 源码与构建

安装器源文件位于 [src/](src/)。修改 `bootstrap.sh.in`、`manager.py` 或 `singbox.py` 后运行 `python3 build.py`，生成单文件安装器并更新本文 SHA-256。提交前执行 `python3 build.py --check` 和 `python3 tests/test.py`，将源码、生成文件与 README 一并提交。安装端仍只需一个脚本。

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
