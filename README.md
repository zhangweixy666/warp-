<div align="center">

<a id="top"></a>

<h1>🚀 warp-go + ShadowQuic + sing-box</h1>

<p><b>Alpine Linux x86_64 上的 WARP、ShadowQuic 与 sing-box 一键部署管理脚本</b></p>

<p>一套装完 · OpenRC 自启 · 崩溃保活 · 命令行 + 交互面板双管理</p>

[![Platform](https://img.shields.io/badge/platform-Alpine%20x86__64-0d597f?style=for-the-badge&logo=alpine-linux)](#-系统要求)
[![WARP](https://img.shields.io/badge/egress-Cloudflare%20WARP-f38020?style=for-the-badge)](https://www.cloudflare.com/products/warp/)
[![ShadowQuic](https://img.shields.io/badge/QUIC-ShadowQuic-8a2be2?style=for-the-badge)](https://github.com/spongebob888/shadowquic)
[![License](https://img.shields.io/badge/license-MIT-blue?style=for-the-badge)](LICENSE)

[⚡ 30 秒上手](#-30-秒上手)　·　[🎯 解决什么](#-这个项目解决什么)　·　[🎛 分模式安装](#-分模式安装)　·　[🧰 管理命令](#-管理命令)　·　[🔐 安全边界](#-版本管理与安全边界)　·　[❓ 常见问题](#-常见问题)

</div>

---

## ⚡ 30 秒上手

```bash
curl -fsSL https://raw.githubusercontent.com/zhangweixy666/warp-/main/install-warp-alpine.sh -o /root/install-warp-alpine.sh \
  && chmod +x /root/install-warp-alpine.sh \
  && sh /root/install-warp-alpine.sh
```

装完就是这样：

| 组件 | 监听 | 凭据 |
|:---|:---|:---|
| WARP SOCKS5 | `127.0.0.1:1080` | 无（仅本机） |
| ShadowQuic | UDP `1443` | `user1` / `changeme` |

**装完立刻做两件事**

1. 改掉默认密码 `user1 / changeme` —— `quic-manager` → 改密码
2. 云安全组放行 **UDP 1443**

> 🔒 WARP 的 `1080` 默认**只监听回环**，不要暴露到公网。
> 📦 `warp` 二进制由脚本从 GitHub Releases 自动下载，仓库不携带二进制副本。

---

## 🎯 这个项目解决什么

在 Alpine 上手动搭这套东西，麻烦点很集中：

| 麻烦点 | 这里的做法 |
|:---|:---|
| WARP 官方客户端在 Alpine 上不好装 | 用独立的 `warp-go` 实现，跑成 `127.0.0.1:1080` 的 SOCKS5 |
| 想要 QUIC 节点又不想买域名证书 | ShadowQuic + JLS SNI 伪装，UDP `1443`，无需域名 |
| 装完不知道怎么切「直连 / 走 WARP」 | `switch-quic direct` / `switch-quic socks` 一条命令切换 |
| 服务挂了没人管 | OpenRC 自启 + 崩溃自动重启 + 保活 |
| 和别的项目共用 `/etc/shadowquic` 相互踩踏 | 归属标记 `.managed-by-warp-go`，无标记**拒绝卸载**、也不乱杀进程 |
| 上游更新了想跟进，又怕生产被改坏 | ShadowQuic 自动跟随最新版 + SHA-256 校验 + 覆盖前备份；也可用环境变量钉死版本 |

> 💡 **默认最小可用**：不带参数就是 `WARP + ShadowQuic`，sing-box 是可选模块，不装不影响主流程。

---

## 🧩 组件一览

| 组件 | 作用 | 默认监听 | 是否默认安装 |
|:---|:---|:---|:---:|
| **WARP**（`warp-go`） | 提供本机 SOCKS5 出口，出口 IP 变为 Cloudflare WARP 的 IP | `127.0.0.1:1080` | ✅ |
| **ShadowQuic** | QUIC 代理服务，可选直连出站或经 WARP 出站 | UDP `:1443` | ✅ |
| **sing-box** | 可选的多协议节点服务（Reality / AnyTLS / TUIC / Hysteria2 / VLESS-WS / VMess-WS） | 按节点配置 | ❌ |

**三种典型用法**

```text
用法 A：只要干净出口
客户端 → WARP SOCKS5(127.0.0.1:1080) → 互联网

用法 B：要一个抗封锁的 QUIC 节点
客户端 → ShadowQuic(UDP 1443) → 直连出站 → 互联网

用法 C：QUIC 节点 + WARP 落地 IP
客户端 → ShadowQuic(UDP 1443) → WARP SOCKS5 → 互联网
```

> 用法 C 就是 `switch-quic socks` 干的事，常用于解锁或换落地 IP。

---

## 🎛 分模式安装

不需要全部组件时，可以只装其中一项：

```bash
sh /root/install-warp-alpine.sh all      # WARP + ShadowQuic（默认）
sh /root/install-warp-alpine.sh warp     # 只装 WARP SOCKS5
sh /root/install-warp-alpine.sh quic     # 只装 ShadowQuic
sh /root/install-warp-alpine.sh remove   # 卸载
```

| 参数 | 含义 |
|:---|:---|
| （无参数）/ `install` / `all` | WARP + ShadowQuic（默认） |
| `warp` | 只装 WARP SOCKS5 |
| `quic` | 只装 ShadowQuic |
| `remove` / `uninstall` | 卸载 |

---

## ⚙️ ShadowQuic 节点默认参数

生成的两份配置（`server-direct.yaml` / `server-socks.yaml`）除出站外参数一致，均按 ShadowQuic `0.4.x` 的**列表式 schema** 编写：

| 参数 | 值 | 说明 |
|:---|:---|:---|
| `bind-addr` | `[::]:1443` | 双栈监听 UDP 1443 |
| `server-name` / `jls-upstream` | `www.bing.com` | 伪装域名。选微软/Akamai 自有基础设施、**非 Cloudflare 托管**，且该域名真实提供 HTTP/3，主动探测不会穿帮 |
| `jls-upstream.rate-limit` | `10000000` | 仅限制**未通过 JLS 认证的转发流量**（即探测者那条路），不影响代理吞吐 |
| `alpn` | `["h3"]` | 必须与伪装域名真实支持的协议一致 |
| `zero-rtt` | `true` | QUIC 0-RTT 首包即数据 |
| `congestion-control` | `bbr` | `bbr3` 在 0.4.x 尚未实现，写了会 warn 并回退 BBR |
| `initial-mtu` / `min-mtu` | `1400` / `1280` | `initial-mtu` 是探测起点；`min-mtu` 取 IPv6 链路最小 MTU（RFC 8200 硬性 1280），同时是黑洞触发后的回落目标 |
| `mtu-discovery` | `true` | 实测可从 1400 自动探测升到 1426 |
| `blackhole-detection` / `blackhole-threshold` | `false` / `20` | 高丢包网络下关掉，避免误判后把 MTU 砸回 `min-mtu`，导致 datagram 模式大 UDP 包静默丢 |
| `max-concurrent-*-streams` | `400` | 每条代理请求/UDP 关联占 1 条 bidi 流，所以这就是单连接并发会话上限。100 对浏览器偏紧，超了会卡在 `open_bi` |
| `stream-receive-window` | `1572864` | 单流接收窗口。1.5 MB 在 200 ms RTT 下约 63 Mbps 单流上限 |
| `receive-window` / `send-window` | `6291456` / `8388608` | 连接级窗口上限。**这才是内存硬顶**——设了它以后缓冲不再随流数线性增长，所以流数可以放心放大 |
| `log-level` | `info` | 初期排障必需：`rtt` / `packet_loss_rate` / `mtu` / `zero rtt accepted` 全是 INFO 级。稳定后可降回 `warn`（记得配日志轮转） |

> 💡 **为什么没开 `user-store` / `restful-api`**：前者会在启动时用存档里的旧密码覆盖 `quic-manager` 菜单刚改的新密码，造成「改完重启又变回去」；后者需在双文件中各占 `127.0.0.1:9090`，会让 `switch-quic` 切换时偶发 bind 冲突，且本项目未提供 API 管理入口。

---

## 🧰 管理命令

### WARP

```bash
warpctl status      # 服务状态
warpctl restart     # 重启
warpctl ip          # 查看当前出口 IP
warpctl log         # 查看日志
warp-manager       # 交互式面板
```

验证出口是否真的走了 WARP：

```bash
curl -x socks5h://127.0.0.1:1080 https://ipv4.icanhazip.com
```

### ShadowQuic

```bash
quic-manager              # 交互式面板（含改密码）

switch-quic direct        # 出站走本机公网 IP
switch-quic socks         # 出站走 WARP SOCKS5
switch-quic status        # 当前模式 + 服务状态
switch-quic restart       # 按当前模式重启
switch-quic stop          # 停止（不误杀外部实例）
```

看端口：

```bash
ss -lntup        # TCP
ss -lunp         # UDP
```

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

## 🏗 架构与数据流

```text
                       ┌─────────────────────────────┐
   客户端 ── UDP/QUIC ─▶│  ShadowQuic  UDP :1443      │
                       └───────────┬─────────────────┘
                                   │
                    ┌──────────────┴──────────────┐
                    │                             │
              direct 出站                  socks 出站
                    │                             │
                    │                   ┌─────────▼──────────┐
                    │                   │ WARP 127.0.0.1:1080│
                    │                   └─────────┬──────────┘
                    │                             │
                    └──────────────┬──────────────┘
                                   ▼
                                互联网
```

**文件位置**

```text
/etc/shadowquic/          ShadowQuic 配置（server-direct.yaml / server-socks.yaml / last-mode）
/opt/warp-go/             warp-go 二进制与日志
/etc/sing-box/            sing-box 配置 / 备份 / 证书 / Reality 密钥
```

---

## 🧪 实测记录

以下结果为在 Alpine 3.23.6 / x86_64 / OpenRC / 122MB RAM 的真实 VPS 上、清空 `/etc/shadowquic` 后执行 `sh install-warp-alpine.sh quic` 从零安装所得：

| 项目 | 结果 |
|:---|:---|
| 安装 | 退出码 `0`，生成两份配置（权限 `600`）+ `.managed-by-warp-go` 标记 |
| 服务 | `status: started`，UDP `1443` 正常监听，版本 `0.4.10` |
| direct 出站 | 出口 IP = 本机 IP；HTTPS `200`；RTT `1.1–2.1ms`；丢包 `0%`；**MTU 由 1400 自动升至 1426** |
| socks 出站 | `switch-quic socks` 后出口 IP 变为 Cloudflare WARP 地址；HTTPS `200` |
| 模式回切 | `switch-quic direct` 进程正确回到 `server-direct.yaml` |

---

## 🔐 版本管理与安全边界

### ShadowQuic 版本策略

默认**自动跟随官方最新 release**：

- 安装前读取本地版本并与官方 tag 比对，同版本跳过（重复执行幂等）
- 版本号双通道获取：GitHub API 优先，失败回退 `releases/latest` 的 302 重定向（避免 API 限流）
- 下载后做 **SHA-256 完整性校验**（比对官方 release API 的 `digest`）
- 覆盖前备份旧二进制到 `/usr/local/bin/shadowquic.bak-<时间戳>`
- 覆盖后**回读版本号二次确认**，防止「替换成功但没生效」的假成功
- 服务在跑且确认归属本仓库时才自动重启；无法确认归属只提示，不擅自动别人的服务

```bash
SHADOWQUIC_VERSION=v0.3.13 sh /root/install-warp-alpine.sh quic   # 钉死版本
SHADOWQUIC_FORCE=1 sh /root/install-warp-alpine.sh quic           # 强制重装
```

### 归属保护（重要）

同机上可能还有 `suoha-plus` 等其他项目在用 `/etc/shadowquic`。本项目的做法是：

- 只有存在 `/etc/shadowquic/.managed-by-warp-go` 标记时，才认为配置归自己管
- 无标记时 `remove` **拒绝卸载并退出**，`switch-quic stop` 也**不会** `pkill -f shadowquic`
- 因此不会出现「装个别的脚本，把正在跑的节点一起杀了」

确实要接管时，先显式认领：

```bash
touch /etc/shadowquic/.managed-by-warp-go
```

### 配置保护

只要 `/etc/shadowquic/server-direct.yaml` 或 `server-socks.yaml` **任一存在**（重装或被其他项目共用），脚本就视为「已配置」，只补齐缺失项，**绝不覆盖已有文件**。新生成的配置文件权限为 `600`（含凭据）。

---

## 🔍 常用排障

```bash
warpctl status                          # WARP 状态
rc-service shadowquic status            # ShadowQuic 服务状态
singbox-status                          # sing-box 状态
ss -lntup                               # 所有监听端口
tail -n 100 /var/log/shadowquic-service.log   # ShadowQuic 日志
tail -n 100 /var/log/sing-box/sing-box.log    # sing-box 日志
```

**逐项检查**

- [ ] 云安全组是否放行 UDP `1443`
- [ ] WARP 是否在 `127.0.0.1:1080` 监听
- [ ] `sing-box check` 是否通过
- [ ] sing-box 节点地址是否填的公网 IP / 域名（**不能填 `127.0.0.1`**）
- [ ] 端口是否被其他程序占用
- [ ] 改完配置有没有重启对应服务
- [ ] ShadowQuic 默认密码改了没有

---

## 🧹 卸载

```bash
sh /root/install-warp-alpine.sh remove   # 卸载 WARP + ShadowQuic
singbox-remove                          # 单独卸载 sing-box
```

> 🛡 **卸载保护**：`remove` 会检查 `/etc/shadowquic/.managed-by-warp-go` 标记。标记不存在说明配置可能由其他项目（如 suoha-plus）创建，脚本会拒绝卸载并退出，避免误删他人配置。

---

## 🧩 系统要求

| 项目 | 要求 |
|:---|:---|
| 系统 | **仅 Alpine Linux** |
| 架构 | **x86_64 / amd64** |
| 权限 | root |
| 依赖 | `curl`、`tar`、`jq`、`openrc`（Alpine 自带） |
| 网络 | 需能访问 GitHub Releases |

---

## ❓ 常见问题

<details>
<summary><b>为什么只支持 Alpine x86_64？</b></summary>

`warp-go` 的预编译二进制和 OpenRC 服务单元都是按 Alpine x86_64 交付的。Debian/Ubuntu 用户建议看 [suoha-plus](https://github.com/zhangweixy666/suoha-plus) 或 [dns-setup](https://github.com/zhangweixy666/dns-setup)。

</details>

<details>
<summary><b>装完连不上，先查什么？</b></summary>

按这个顺序：

1. `ss -lunp | grep 1443` —— 有没有真的在监听
2. 云安全组放行 UDP `1443` 了吗
3. `switch-quic status` 和 `rc-service shadowquic status`
4. `tail -n 100 /var/log/shadowquic-service.log`
5. 如果用的是 `socks` 模式，先确认 WARP 自己通：`curl -x socks5h://127.0.0.1:1080 https://ipv4.icanhazip.com`

</details>

<details>
<summary><b><code>direct</code> 和 <code>socks</code> 出站到底差在哪？</b></summary>

- `direct`：ShadowQuic 直接用自己的公网 IP 出站，链路最短、延迟最低
- `socks`：ShadowQuic 把流量交给本机 WARP 的 SOCKS5，落地 IP 变成 Cloudflare WARP 的 IP，常用于解锁或换地区

切换只用一条命令，配置是两份 YAML 文件，随时可以切回去。

</details>

<details>
<summary><b><code>socks</code> 模式下 UDP 流量会走 WARP 吗？</b></summary>

**不会。** 这一点必须说清楚，否则很容易误判：

- WARP 的 H3 Proxy 模式建立在 plain CONNECT 之上，那是**字节流**隧道，天生装不了数据报
- `warp-go` 的 SOCKS5 `UDP ASSOCIATE` 实现里明确写着：UDP 报文**不经过 WARP 隧道**，直接从本机协议栈发出（源码 `tunnel/udp.go` 头注释）
- 因此 `socks` 模式的实际行为是：**TCP 走 WARP 出口，UDP 走 VPS 本机出口**
- 更糟的是，部分环境下这个本地中继本身也不通（实测 `UDP ASSOCIATE` 返回成功、端口也绑定了，但发出的数据报永远收不到回包），表现就是 ShadowQuic 日志里 `Outbound unavailable` 卡 10 秒后超时

**实际影响**：`socks` 模式下只有 TCP 类应用（网页、SSH、API）能真正换落地 IP；DNS、QUIC/HTTP3、游戏、语音这类 UDP 流量要么回落到本机 IP，要么直接失败。

**怎么办**：

- 只需要换 TCP 落地 IP（解锁流媒体、访问区域限定网站）→ `socks` 模式够用
- 需要 UDP 也走 WARP → 本项目做不到，得换 Connect-IP 方案（TUN 设备 + WARP 的 IP 模式），或改用 sing-box 的 wireguard 出站接 WARP
- 只想要 UDP 通、不在乎落地 IP → 用 `direct` 模式，UDP 直连正常（实测 DNS 往返正常）

</details>

<details>
<summary><b>会不会把同机别的 shadowquic 杀掉？</b></summary>

不会。本项目用 `/etc/shadowquic/.managed-by-warp-go` 标记判定归属：

- 无标记 → 拒绝卸载、跳过停止
- `start` 时也用 `rc-service status` + `/run/shadowquic.pid` 精确判定，不用 `pgrep -f 'shadowquic -c'` 把外部进程误判成本服务

> 这条是踩过血坑改的：早期版本用 `pkill -f shadowquic`，同机其他项目（比如 suoha-plus）的生产进程会被一并杀掉。

</details>

<details>
<summary><b>ShadowQuic 自动更新会不会把生产搞坏？</b></summary>

有防护：

- 同版本跳过，不重复下载
- SHA-256 校验不过就**拒绝安装**
- 覆盖前自动备份旧二进制
- 覆盖后回读版本确认
- 只有确认归属本仓库时才重启服务

不想跟随上游就用 `SHADOWQUIC_VERSION=v0.3.13` 钉死。

> ⚠️ `config_shadowquic()` 的「配置已存在则跳过覆盖」保护意味着：**已部署的机器重跑脚本不会自动套用新配置**。要验证新配置，需先移走 `/etc/shadowquic/server-*.yaml`（备份后再删）。

</details>

<details>
<summary><b>sing-box 模块是必需的吗？</b></summary>

不是。默认只装 WARP + ShadowQuic。需要多协议节点时再执行 `sh /root/install-warp-alpine.sh singbox-install`，它只装程序和管理器，**不会自动创建节点配置**。

</details>

<details>
<summary><b><code>singbox-remove</code> 会删我的配置吗？</b></summary>

不会。它会保留 `/etc/sing-box/` 下的 `config.json`、证书和 `backups/`，只卸载程序和服务。

</details>

<details>
<summary><b>为什么仓库里没有 <code>warp</code> 二进制？</b></summary>

因为它有 8.5 MB，且容易与 Release 资产漂移。现在统一从 GitHub Releases 下载，仓库只保留脚本与源码归档（`warp-go-src-*.tar.gz`）。

</details>

---

## 📜 更新记录

### 2026-11-14 — 配置参数二轮调优 + `socks` 模式 UDP 行为澄清

> 核心变化：**参数从「能连通」升级到「敢长期跑」**。已部署机器需手动应用（重跑脚本不会覆盖已有配置）。

- 🔌 `blackhole-detection` `true` → **`false`**（阈值 30 → 20）：高丢包网络下黑洞误判会把 MTU 砸回下限，`over-stream: false` 时大 UDP 包直接静默丢
- 📏 `min-mtu` `1200` → **`1280`**：1200 对 IPv6 无意义（RFC 8200 链路下限就是 1280），且它是黑洞回落目标，设太低等于自断大包
- 🚀 `max-concurrent-*-streams` `100` → **`400`**：这个值等于单连接并发会话上限，100 会让浏览器卡在 `open_bi` 排队
- 📊 `stream-receive-window` `1 MB` → **`1.5 MB`**：1 MB 在 200 ms RTT 下单流只有约 42 Mbps
- 🎚 `receive-window` `8 MB` → **`6 MB`**、`send-window` 保持 `8 MB`：`receive-window` 才是内存硬顶，设了它流数可放心放大
- 🔍 `log-level` `warn` → **`info`**：`rtt` / `packet_loss_rate` / `mtu` 全是 INFO 级，`warn` 下排障等于蒙眼。**务必配日志轮转**，否则会写满磁盘
- 🧠 新增 FAQ 澄清：**`socks` 模式下 UDP 不走 WARP**（warp-go 的 UDP ASSOCIATE 是本地直出，且实测中继不通），只有 TCP 会换落地 IP
- 🧪 双配置真机验证：两份 YAML 均通过 `shadowquic 0.4.10` 解析；`direct` 模式 TCP + UDP 端到端全通

<details>
<summary><b>📚 详细说明与历史版本</b></summary>

<br>

**2026-11-14 详细**

- 🔌 **黑洞检测为什么改回默认**：`blackhole-detection: true` 时检测到黑洞会把 MTU 重置为 `min-mtu`。高丢包线路上误判很常见，一回落就影响 `over-stream: false` 的 datagram 大包（官方 issue #4 作者原话：*particularly harmful for udp over datagram*）。官方文档也建议高丢包网络关掉
- 📏 **`min-mtu` 为什么是 1280**：它有两个身份——MTU 探测下限、黑洞回落目标。IPv6 链路最小 MTU 由 RFC 8200 硬性规定为 1280，设 1200 对 v6 客户端毫无收益，对 v4 也只是让回落更痛
- 🚀 **流数为什么能放大**：`max-concurrent-bidi-streams` 是会话上限，但内存上限由 `receive-window` 单独控制。没设 `receive-window` 时才是最坏 `流数 × stream-receive-window`（默认 1000 × 5 MB）；一旦设了，两者解耦
- 🧠 **`socks` 模式 UDP 的真实行为**：`warp-go` 源码 `tunnel/udp.go` 头注释写明 UDP here does NOT go through the WARP tunnel —— H3 Proxy 基于 plain CONNECT，只能承载字节流；WARP 自身只在 Connect-IP 模式（需 TUN 设备）代理 UDP。真机实测 `UDP ASSOCIATE` 返回 `rep=0` 且端口确实绑定，但发出的 DNS 查询永远收不到回包，ShadowQuic 侧表现为 10 秒后 `Outbound unavailable`
- 🧪 **验证方法**：临时把两份 YAML 的 1443 改到 15443/15444 起临时实例，各自配一个 SOCKS5 客户端做代理，`curl --proxy socks5h://` 校验出口 IP，再用 SOCKS5 UDP ASSOCIATE + DNS 查询校验 UDP 通路。`--socks5-hostname` 在部分 curl 版本会绕开代理直连，必须用 `--proxy socks5h://` 才能验证真实链路

**2026-11-11 — ShadowQuic 配置同步至 0.4.x 最佳实践**

> 核心变化：**配置结构与「能连通」的调优参数**。已部署机器需手动应用（见上方 FAQ）。

- 🎭 伪装域名 `www.apple.com` → **`www.bing.com`**
- 🧱 配置结构改为 0.4.x 要求的 `inbounds:` / `outbounds:` 列表 + 显式 `tag` + `default-outbound`
- 🛡 MTU 三项：`min-mtu` 1300 → **1200**、`initial-mtu` 1300 → **1400** + `mtu-discovery: true`、`blackhole-detection` → **`true` + 阈值 30**
- ⚡ `jls-upstream.rate-limit` 1 Mbps → **10 Mbps**
- 📉 `log-level` `info` → **`warn`**
- 💾 小内存机保护：`max-concurrent-*-streams` 100、`stream-receive-window` 1 MB、`receive/send-window` 8 MB
- ✨ `direct` 出站新增 `dns-strategy: prefer-ipv4` 与 `tcp-keep-alive: true`
- 🚫 刻意不启用 `user-store`（旧密码覆盖新密码）与 `restful-api`（双文件争抢 `127.0.0.1:9090`）

**2026-11-11 详细**

- 🎭 `www.apple.com` **不广播 HTTP/3**（无 Alt-Svc），配 `alpn: ["h3"]` 时主动探测一握手就穿帮。`www.bing.com` 属微软/Akamai 自有基础设施（非 Cloudflare 托管），实测 QUIC + H3 均正常
- 🛡 `min-mtu` 是 QUIC 载荷下限，取值偏高（如 1380）在 PPPoE / 隧道 / 移动网下会直接黑洞，表现为「握手成功但传不动」
- ⚡ `rate-limit` 只限制未通过 JLS 认证的转发流量（探测者那条路），不影响代理吞吐；1 Mbps 会让伪装站慢到可疑
- 💾 默认值单连接最坏缓冲可达 GB 级，小内存机必须压
- 🧪 Alpine 3.23.6 / x86_64 / OpenRC / 122 MB RAM 真机清空后从零安装：退出码 0，UDP 1443 正常，direct 出站 RTT 1.1–2.1 ms、0% 丢包、MTU 自动升至 1426，socks 出站出口 IP 正确变为 WARP 地址

**2026-10-01 — ShadowQuic 改为自动跟随官方最新版**

- 🔄 `install_shadowquic` 不再「已安装就跳过」，改为拉取最新 release 并覆盖升级（0.3.12 → 0.4.0 真机实测通过）
- ✅ 同版本跳过，保持重复执行幂等
- 🔐 版本号双通道（API + 302 重定向），下载做 SHA-256 校验
- 💾 覆盖前备份旧二进制，覆盖后回读版本二次确认
- 🔧 新增 `SHADOWQUIC_VERSION` 钉版本、`SHADOWQUIC_FORCE=1` 强制重装
- 🩹 下载失败按 HTTP 状态码精确诊断（`404` = 版本不存在，其他才是网络问题）
- 🩹 断网时保留当前可用版本且命令不中断

**2026-09-01 — sing-box 管理器改为自动同步上游最新版**

`singbox-install` 不再钉固定 commit，改为跟随 `-singbox1.3.x-vless-anytls` 的 `main`；新增 `SINGBOX_MANAGER_REF` 可钉任意 commit/tag/分支；同步失败时区分「本地已有则继续」与「本地没有则报错」。

**2026-09-01 — 仓库卫生与许可证补全**

移除仓库内 8.5 MB 的 `warp` 二进制副本（与 Release 资产完全一致，纯冗余）；源码包补入 `LICENSE` 与 `UPSTREAM-NOTES.md`，4 个 `.go` 文件加 SPDX 头；`.gitignore` 改为匹配本仓库形态；新增「源码与构建」章节。

**2026-08-31 — Alpine 真机两轮全量实测**

移除 `set -o pipefail`（busybox ash 下会让 `$(curl | grep | sed)` 失败触发 `set -e`，导致所有下载失败提示变成死代码）；三处下载统一 `curl -fsSL` + 显式失败捕获；`remove` / `switch-quic` / `quic-manager` 不再 `pkill -f shadowquic`，改归属标记判定；`start_shadowquic_checked` 改用 `rc-service status` + pid 文件精确判定；`sb-on/off` 写回前 `chmod 600`；配置保护由「两份都存在」改为「任一存在」；补 `mkdir -p /var/log/shadowquic` 与绝对路径 `exec`；清理一处无效 UTF-8 字节；兜底版本升到 `v0.3.13`；安装完输出默认凭据安全提示。

**2026-08-30 — 脚本修订**

`warpctl log` 日志路径修正（`/opt/warp-go/warp.log`）；`config_shadowquic` 不再无条件覆盖已有配置；`remove` 未删净时改为警告而非误报成功；修 2 处乱码文案。

</details>

---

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

预编译二进制通过 [GitHub Releases](https://github.com/zhangweixy666/warp-/releases) 分发。本地已有 `/usr/local/bin/warp`、`/root/warp`、`/home/warp`、`/tmp/warp` 时安装脚本会优先复用。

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

</div>