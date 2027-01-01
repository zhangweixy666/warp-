<div align="center">

<a id="top"></a>

<h1>🚀 warp-go + ShadowQuic + sing-box</h1>

<p><b>Alpine Linux x86_64 上的 WARP、ShadowQuic 与 sing-box 一键部署管理脚本</b></p>

<p>一套装完 · OpenRC 自启 · 崩溃保活 · 命令行 + 交互面板双管理 · 支持 ShadowQuic 指定版本升降级</p>

[![Platform](https://img.shields.io/badge/platform-Alpine%20x86__64-0d597f?style=for-the-badge&logo=alpine-linux)](#install)
[![WARP](https://img.shields.io/badge/egress-Cloudflare%20WARP-f38020?style=for-the-badge)](https://www.cloudflare.com/products/warp/)
[![ShadowQuic](https://img.shields.io/badge/QUIC-ShadowQuic-8a2be2?style=for-the-badge)](https://github.com/spongebob888/shadowquic)
[![License](https://img.shields.io/badge/license-MIT-blue?style=for-the-badge)](LICENSE)

[安装](#install) · [版本升降级](#sqver) · [ShadowQuic 管理](#manage) · [WARP 管理](#warp) · [sing-box](#singbox) · [排错](#exit6) · [客户端](#offline)

</div>

> 适用环境：Alpine Linux x86_64，已运行 OpenRC，使用 `root` 登录。升级/降级 ShadowQuic 会短暂重启服务，请先保留独立 SSH 连接。

<a id="install"></a>
## ⚡ 安装（常用命令放最前）

### 1. 完整安装 / 覆盖更新（WARP + ShadowQuic）

```sh
(set -e; cd /root; f=$(mktemp ./warp.XXXXXX); trap 'rm -f "$f"' EXIT; wget -T 30 -O "$f" https://raw.githubusercontent.com/zhangweixy666/warp-/main/install-warp-alpine.sh; echo "cdf01f12df5cbcd5317d4ff1a863c72b05ae1f379d6648890b15b9b3ef73e0b2  $f" | sha256sum -c -; sh -n "$f"; mv -f "$f" install-warp-alpine.sh; sh ./install-warp-alpine.sh all)
```

<sub>下载安装器并校验官方 SHA-256 后执行 all：全新安装，或已有服务普通覆盖（自动升级 ShadowQuic 到上游最新版、不降级，保留现有配置）。</sub>

### 2. 只安装 / 覆盖更新 ShadowQuic（不动 WARP）

```sh
cd /root && sh ./install-warp-alpine.sh quic
```

<sub>仅处理 ShadowQuic 模块（全新安装默认 ShadowQuic 0.5.2 并内置 FEC；使用 /root/install-warp-alpine.sh，已由第 1 步保存到 /root）。</sub>

### 3. 只安装 / 覆盖更新 WARP

```sh
cd /root && sh ./install-warp-alpine.sh warp
```

<sub>仅处理 WARP 模块，SOCKS5 只监听 127.0.0.1:1080。</sub>

### 4. 只更新管理脚本、保留当前 ShadowQuic 版本

```sh
cd /root && SHADOWQUIC_VERSION=$(/usr/local/bin/shadowquic -V | awk '{print $2}') sh ./install-warp-alpine.sh quic
```

<sub>先执行第一节第 1 步保存最新安装器（或在已保存安装器后直接运行）；将本机当前版本写回，只同步新版管理脚本而不改变 ShadowQuic 版本。</sub>

<a id="sqver"></a>
## 🔄 ShadowQuic 版本升降级

支持 **0.4.15 及以上任意版本**（0.4.x / 0.5.x / 更高版本均可），自动查询上游官方 SHA-256 并校验；**保留现有配置、端口、模式和凭据**，失败自动回滚。

### 1. 查看当前版本和最新版本

```sh
switch-quic check-update
```

<sub>显示本机版本、上游最新版及是否有更新。</sub>

### 2. 升级到最新版（一键）

```sh
switch-quic update
```

<sub>自动更新到上游最新正式版（保留配置，不再限制在 0.4.x）。</sub>

### 3. 指定版本升级或降级（最常用）

```sh
switch-quic update 0.5.2
```

<sub>升级到指定版本（把 0.5.2 换成你要的版本号即可，不能低于 0.4.15）。</sub>

```sh
switch-quic update 0.4.15
```

<sub>降级回指定版本（例如从 0.5.x 降回 0.4.15；会自动获取对应版本的官方 SHA-256，不用手填哈希）。</sub>

### 4. 用安装器只把 ShadowQuic 装到指定版本

```sh
SHADOWQUIC_VERSION=0.4.15 sh /root/install-warp-alpine.sh quic
```

<sub>通过安装器指定版本（同样支持 >=0.4.15 任意版本，SHADOWQUIC_SHA256 可不填）。</sub>

### 5. 重装 ShadowQuic 并清空重生成配置（会换凭据）

```sh
sh /root/install-warp-alpine.sh force-quic
```

<sub>重建三份配置、重置端口为 UDP 1443、模式为 direct，凭据会重新生成（需同步修改客户端）。</sub>

<a id="manage"></a>
## 🧰 ShadowQuic 管理命令

### 1. 交互菜单

```sh
quic-manager
```

<sub>打开菜单：f 开关 FEC，v 检查最新版，u 输入版本号升级/降级（直接回车升级到最新版）。</sub>

### 2. 查看状态与模式

```sh
switch-quic status
```

<sub>查看当前模式（direct / socks / hybrid）与监听进程 PID。</sub>

```sh
switch-quic health
```

<sub>健康检查：版本、进程、RSS/CPU、磁盘、UDP 监听与三份 YAML 结构。</sub>

### 3. 切换出口模式

```sh
switch-quic direct
```

<sub>直连模式：TCP 和 UDP 都直接走 VPS 出口。</sub>

```sh
switch-quic socks
```

<sub>SOCKS 模式：TCP/UDP 尽量走本机 WARP SOCKS（部分 SOCKS UDP 中继可能失败或直出）。</sub>

```sh
switch-quic hybrid
```

<sub>混合模式：TCP 走 WARP、UDP 走 VPS 直连（不是全流量 WARP）。</sub>

### 4. 启停与重启

```sh
switch-quic restart
```

<sub>重启 ShadowQuic（会按当前 last-mode 模式启动并验活）。</sub>

```sh
switch-quic stop
```

<sub>停止 ShadowQuic 服务。</sub>

```sh
switch-quic start
```

<sub>启动 ShadowQuic 服务。</sub>

### 5. FEC 前向纠错开关（ShadowQuic 0.5.0 及以上）

```sh
switch-quic fec on
```

<sub>开启 FEC（默认模板：上传/下载 tx/rx 均 enable + adaptive，参数随客户端协商）。</sub>

```sh
switch-quic fec off
```

<sub>关闭 FEC（从配置移除 fec 块，备份保留以便重开）。</sub>

### 6. 凭据、密码、档位、日志

```sh
switch-quic credentials
```

<sub>在 VPS 交互终端查看用户名和密码（复制时去掉引号）。</sub>

```sh
switch-quic passwd
```

<sub>交互修改三份配置的统一用户名和密码（密码至少 16 位）。</sub>

```sh
switch-quic profile balanced
```

<sub>切换传输档位（可选 small / balanced / fast）。</sub>

```sh
switch-quic level info
```

<sub>临时调整日志等级（排障用 warn/info/debug/error，排障后建议切回 warn）。</sub>

```sh
switch-quic log
```

<sub>查看当前模式最近 40 行日志。</sub>

```sh
switch-quic edit
```

<sub>编辑当前模式配置的临时副本，校验通过后再替换并重启。</sub>

<a id="warp"></a>
## 🌐 WARP 管理命令

```sh
warp-manager
```

<sub>打开 WARP 总面板。</sub>

```sh
warpctl health
```

<sub>检查 WARP 进程与本机 SOCKS 出口健康状态。</sub>

```sh
warpctl restart
```

<sub>重启 WARP 服务（ShadowQuic 不受影响）。</sub>

<a id="singbox"></a>
## 🧩 sing-box（可选模块）

只有执行过 `all` 或 `force` 才会写入以下管理命令。

### 1. 安装 sing-box（不自动创建节点）

```sh
sh /root/install-warp-alpine.sh singbox-install
```

<sub>安装 sing-box 内核并同步上游管理脚本。</sub>

### 2. 打开节点管理菜单

```sh
singbox-manager
```

<sub>交互式创建/管理节点（支持 VLESS Reality、AnyTLS、TUIC、Hysteria2、WS 等）。</sub>

### 3. 查看状态与重启

```sh
singbox-status
```

<sub>查看 sing-box 进程与配置校验状态。</sub>

```sh
singbox-restart
```

<sub>校验配置后重启 sing-box。</sub>

### 4. 让 sing-box 接入 / 断开 WARP

```sh
sb-on
```

<sub>让 sing-box 出站走 WARP（只重启 sing-box，不重启 ShadowQuic）。</sub>

```sh
sb-off
```

<sub>撤销本工具创建的 WARP 出站并恢复原出站（不影响 ShadowQuic）。</sub>

### 5. 备份与恢复

```sh
singbox-backup
```

<sub>手动备份 sing-box 配置与参数。</sub>

```sh
singbox-restore
```

<sub>恢复最近一次手动备份，失败时回滚。</sub>

### 6. 卸载 sing-box 程序

```sh
sh /root/install-warp-alpine.sh singbox-remove
```

<sub>删除 sing-box 程序与自启项，保留 /etc/sing-box/ 下的配置、证书和备份。</sub>

<a id="offline"></a>
## 📦 版本规则与回滚

- **默认版本**：全新安装默认 `ShadowQuic 0.5.2` x86_64 musl（内置官方哈希）与 `warp v1`，配置默认带 FEC；已有安装执行普通 `quic` 覆盖时自动升级到上游最新版，若本机已不低于最新版或暂时查不到上游则保留本机版本。
- **FEC 与版本兼容**：FEC 自 ShadowQuic `0.5.0` 起支持；`0.4.15` / `0.4.16` 会拒绝 `fec` 字段，因此降级到 `<0.5.0` 时脚本会自动把 `fec` 从配置剥离并暂存，升回 `>=0.5.0` 时自动恢复（也可随时用 `switch-quic fec on|off` 手动开关）。
- **手动升降级**：`switch-quic update <版本号>` 最低接受 `0.4.15`、不设上限；官方 Release 有对应 `shadowquic-x86_64-linux-musl` 资产且提供官方 SHA-256 才会安装。
- **备份位置**：每次变更前自动备份到 `/var/lib/warp-alpine/upgrade/` 或 `config/`，每类每服务保留最近 3 组。
- **回滚保护**：下载/哈希/版本校验或启动验活失败时，自动恢复事务前的二进制、配置与运行状态。
- **客户端配置要点**：协议 ShadowQuic（UDP），默认端口 `1443`，SNI / server-name 为 `www.bing.com`，alpn `h3`；公网/NAT 需放行或映射 **UDP** 端口。客户端二进制请到 [shadowquic releases](https://github.com/spongebob888/shadowquic/releases) 下载与服务端对应的版本。
- **husi 客户端与 FEC**：husi 客户端选协议 `ShadowQUIC`（非 SunnyQUIC），填地址、端口 `1443`、用户名/密码、SNI `www.bing.com`、ALPN `h3`；需要 FEC 时在节点编辑页的「前向纠错（FEC）」里把「上传」和「下载」开关都打开（纠错模式选「默认」即可走协商；服务端需为 `0.5.0+` 且已 `switch-quic fec on`）。分享链接 `sq://` 不携带 FEC 参数，导入后需手动开启。

<a id="exit6"></a>
## 🛠️ 排错速查

| 退出码 | 含义与处理 |
|---|---|
| 2 | 参数错误：检查版本号是否 >=0.4.15 且形如 `0.5.2` |
| 3 | 配置格式或模式无效：用 `switch-quic edit` 检查 YAML |
| 4 | 服务启动或端口监听失败：看 `switch-quic log`，确认 UDP 端口未被其他程序占用 |
| 5 | 下载失败或 SHA-256/版本校验失败：检查网络与 GitHub 连通性，或该版本无对应 musl 包 |
| 6 | 检测到符号链接或非常规文件：人工确认路径后重试 |
| 7 | 管理锁忙：另一个安装/更新任务正在运行，稍等重试 |
| 8 | 磁盘空间不足或备份恢复异常：检查磁盘与 `/var/lib/warp-alpine/` |

## 🗑️ 卸载

```sh
sh /root/install-warp-alpine.sh remove
```

<sub>停止并移除受管理的 WARP 和 ShadowQuic 程序及服务；保留配置、备份和日志。</sub>

<a id="test"></a>
## 📚 源码、测试与致谢

- 修改源码（`src/bootstrap.sh.in`、`src/manager.py`、`src/singbox.py`）后执行：

```sh
python3 build.py
```

<sub>重新生成 install-warp-alpine.sh 并同步 README 中的安装器 SHA-256。</sub>

```sh
python3 build.py --check && python3 tests/test.py
```

<sub>检查构建一致性并运行回归测试。</sub>

- 更多下载排错见 [OFFLINE-DOWNLOAD.md](OFFLINE-DOWNLOAD.md)。
- 相关项目：[suoha-plus](https://github.com/zhangweixy666/suoha-plus) · [-singbox1.3.x-vless-anytls](https://github.com/zhangweixy666/-singbox1.3.x-vless-anytls) · [dns-setup](https://github.com/zhangweixy666/dns-setup)
### 🙏 致谢与许可

[![ShadowQuic](https://img.shields.io/badge/ShadowQuic-spongebob888-blueviolet)](https://github.com/spongebob888/shadowquic)
[![sing-box](https://img.shields.io/badge/sing--box-SagerNet-orange)](https://github.com/SagerNet/sing-box)
[![License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

- **许可**：MIT（© 2026 zhangweixy666）· 仅供学习研究及在自有/获授权服务器上使用。
- 运行时下载的第三方组件（ShadowQuic、sing-box、Cloudflare WARP）分别受其自身许可证约束。

<div align="center">

**[⬆ 回到顶部](#top)**

Made with 🚀 by [zhangweixy666](https://github.com/zhangweixy666)

</div>
