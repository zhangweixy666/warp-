# 离线 / 弱网络环境补充下载教程

适用：VPS 到 GitHub 直连不稳、CDN 被限速、或机房只放行特定出口。安装器本身不做镜像重试，所有下载都是**单地址 + SHA-256 钉死**，因此离线方案的正解是「先在能上网的机器取包 → 传到 VPS → 预置到安装器检查的路径 → 让安装器自己判定已就绪并跳过下载」。

## 0. 安装器到底会下载什么

| 用途 | 下载地址 | 落地路径 | 内置 SHA-256 校验 |
|---|---|---|---|
| WARP 内核 | `https://github.com/zhangweixy666/warp-/releases/download/v1/warp` | `/usr/local/bin/warp` | `WARP_SHA = 32f8c988a0ea72913dd1c4222adfe3b2c9dbed93d0aa0243a5d9ec957aeae3a0` |
| ShadowQuic | `https://github.com/spongebob888/shadowquic/releases/download/v0.4.15/shadowquic-x86_64-linux-musl` | `/usr/local/bin/shadowquic` | `SQ_SHA = 394decdc83e8f681ad2a30d158383381a34341cfa58d6b165f760a1385eb3630` |
| sing-box 管理器 | `https://raw.githubusercontent.com/zhangweixy666/-singbox1.3.x-vless-anytls/main/singbox-manager.sh` | `/usr/local/bin/singbox-manager.sh` | 校验首行 `#!/bin/sh` |
| 系统依赖 | Alpine APK 源 | — | — |

架构约束：三个资产全是 **x86_64 / musl**，ARM64 机器无对应构建。

摘要为 2026-12-13 实测值与脚本内置值逐字一致。

## 1. 在能上网的机器上取包

```sh
mkdir -p pkg && cd pkg

# 1) WARP 内核（v1 发布资产，文件名就叫 warp，无后缀）
wget -O warp https://github.com/zhangweixy666/warp-/releases/download/v1/warp

# 2) ShadowQuic 0.4.15 musl 版
wget -O shadowquic-x86_64-linux-musl \
  https://github.com/spongebob888/shadowquic/releases/download/v0.4.15/shadowquic-x86_64-linux-musl

# 3) sing-box 管理器脚本
wget -O singbox-manager.sh \
  https://raw.githubusercontent.com/zhangweixy666/-singbox1.3.x-vless-anytls/main/singbox-manager.sh

sha256sum warp shadowquic-x86_64-linux-musl singbox-manager.sh
```

把 `warp` 与 `shadowquic` 的摘要跟 `install-warp-alpine.sh` 里的 `WARP_SHA`、`SQ_SHA` 逐字比对：

```sh
grep -E '^(WARP_SHA|SQ_SHA)' -n install-warp-alpine.sh
```

**不一致就停手**。安装器会二次校验，摘要不符直接退出码 5，不会带着错包跑下去。

## 2. 传到 VPS

```sh
# 有 scp（注意端口参数是大写 -P）
scp -P 22 pkg/warp pkg/shadowquic-x86_64-linux-musl pkg/singbox-manager.sh root@<VPS_IP>:/root/pkg/

# 没有 scp：中转机开一次性 HTTP 服务，VPS 用 wget 拉
cd pkg && python3 -m http.server 8899      # 在中转机上执行
wget -P /root/pkg http://<中转机IP>:8899/warp
wget -P /root/pkg http://<中转机IP>:8899/shadowquic-x86_64-linux-musl
wget -P /root/pkg http://<中转机IP>:8899/singbox-manager.sh
```

传完在 VPS 上复核一遍摘要，防止传输截断：

```sh
sha256sum /root/pkg/*
```

## 3. 预置到安装器认定的位置

安装器逻辑（`binary()`）：目标路径已存在、摘要等于内置 SHA、且有执行位时，**直接判定就绪并返回，不再请求网络**。所以离线预置等于替它把包放好并给执行位。

```sh
install -m 0755 /root/pkg/warp /usr/local/bin/warp
install -m 0755 /root/pkg/shadowquic-x86_64-linux-musl /usr/local/bin/shadowquic
/usr/local/bin/shadowquic -V      # 必须回 0.4.15，版本不对后续会拒
```

注意：预置命中时不触发 `-V` 自动校验，**版本要自己核**。

可选的 sing-box 管理器也预置好（`singbox-install` 在 curl 失败时会退回复用本地已有版本，前提是文件可执行）：

```sh
install -m 0755 /root/pkg/singbox-manager.sh /usr/local/bin/singbox-manager.sh
```

## 4. 装依赖并跑安装器

`apk add` 这一段脚本不会跳过，机器必须能连 Alpine 源。纯内网环境请先配好本地仓库或镜像：

```sh
# 可选：换更快镜像
sed -i 's|dl-cdn.alpinelinux.org|mirrors.tuna.tsinghua.edu.cn|g' /etc/apk/repositories
apk update

cd /root && sh install-warp-alpine.sh all
```

安装器会自动跳过两个已就绪的二进制，仍会重建服务、配置、OpenRC 自启与归属标记。

## 5. 校验与收工

```sh
switch-quic status
switch-quic health
warpctl health
switch-quic credentials    # 仅在可信本机终端查看，勿截图外发
```

看到 `[✓] 系统: Alpine Linux x86_64` 之后没有下载进度、直接进入服务安装，说明预置命中。若仍出现 `无法连接` 或退出码 5，按顺序排查：

1. 路径是否写错（必须是 `/usr/local/bin`，不是 `/root/pkg`）；
2. 执行位是否丢失（`chmod 755`）；
3. 摘要是否与脚本内置值逐字一致（大小写、是否漏位）；
4. ShadowQuic 是否 0.4.15（`-V`）；
5. `SHADOWQUIC_FORCE=1` 会强制重新下载，离线场景不要设它。

## 6. 需要更高的 0.4.x

脚本只钉 0.4.15；换版本必须同时给版本号和可信摘要：

```sh
SHADOWQUIC_VERSION=0.4.16 SHADOWQUIC_SHA256=<64位sha256> sh /root/install-warp-alpine.sh quic
```

离线升级同一套路：把新二进制预置成 `/usr/local/bin/shadowquic`，**同时**用 `SHADOWQUIC_VERSION` 声明版本号，否则脚本按 0.4.15 的摘要比对，会判定不匹配而重新下载。

## 一图流程

```
能上网的机器                    VPS（Alpine x86_64）
  wget 三个包  ──scp/wget──▶  /root/pkg/  ──install -m755──▶  /usr/local/bin/{warp,shadowquic,singbox-manager.sh}
  sha256sum 比对脚本内置      sha256sum 复核               sh install-warp-alpine.sh all（跳过下载）
```
