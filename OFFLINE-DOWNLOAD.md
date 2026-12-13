# wget 下载命令 / 弱网络补充下载

本文只讲一件事：**用 wget 把安装器需要的三个文件拉下来**。安装器内部用 curl，但 curl 不在的环境（包括很多精简 Alpine）用 wget 也一样能完成，地址与落地路径跟安装器完全一致。

## 1. 安装器要的三个文件

| 资产 | 下载地址 | 落地路径 | 摘要 |
|---|---|---|---|
| WARP 内核 | `https://github.com/zhangweixy666/warp-/releases/download/v1/warp` | `/usr/local/bin/warp` | `32f8c988a0ea72913dd1c4222adfe3b2c9dbed93d0aa0243a5d9ec957aeae3a0` |
| ShadowQuic 0.4.15 | `https://github.com/spongebob888/shadowquic/releases/download/v0.4.15/shadowquic-x86_64-linux-musl` | `/usr/local/bin/shadowquic` | `394decdc83e8f681ad2a30d158383381a34341cfa58d6b165f760a1385eb3630` |
| sing-box 管理器（可选） | `https://raw.githubusercontent.com/zhangweixy666/-singbox1.3.x-vless-anytls/main/singbox-manager.sh` | `/usr/local/bin/singbox-manager.sh` | 首行 `#!/bin/sh` |

全部是 **x86_64 / musl**，ARM64 无对应构建。sha256 为实测值与脚本内置常量逐字一致。

## 2. 基础 wget 命令

```sh
mkdir -p /root/pkg && cd /root/pkg

wget -c -O warp \
  https://github.com/zhangweixy666/warp-/releases/download/v1/warp

wget -c -O shadowquic-x86_64-linux-musl \
  https://github.com/spongebob888/shadowquic/releases/download/v0.4.15/shadowquic-x86_64-linux-musl

wget -c -O singbox-manager.sh \
  https://raw.githubusercontent.com/zhangweixy666/-singbox1.3.x-vless-anytls/main/singbox-manager.sh

sha256sum warp shadowquic-x86_64-linux-musl singbox-manager.sh
```

`-c` 断点续传：GitHub 大文件断到一半时重跑同一条命令即可接着下。`-O` 指定落盘名，因为 v1 的资产本来就叫 `warp`，不加 `-O` 也能得到同名文件。

**跟脚本常量逐字比对**：

```sh
grep -E '^(WARP_SHA|SQ_SHA)' /root/install-warp-alpine.sh
```

不一致就重下，不要带着错包往下走，安装器会二次校验并退出码 5。

## 3. 直连超时的 wget 用法

```sh
# HTTP/HTTPS 代理（-e 是 wgetrc 参数语法）
wget -c -e use_proxy=yes -e https_proxy=http://<代理IP>:<端口> \
  -O warp https://github.com/zhangweixy666/warp-/releases/download/v1/warp

# 只对本次使用代理，也可用环境变量
export https_proxy=http://<代理IP>:<端口>
wget -c -O warp https://github.com/zhangweixy666/warp-/releases/download/v1/warp
unset https_proxy

# 忽略 TLS 证书问题（自签中转用，不建议长期）
wget -c --no-check-certificate -O warp <地址>

# 加重试与超时，防止卡死
wget -c --tries=5 --timeout=30 --waitretry=5 -O warp <地址>

# 只打印响应头确认地址活着，不下载
wget --spider -S <地址>
```

## 4. 走中转机（VPS 完全连不上 GitHub）

在能上网的机器上下好包，开一次性 HTTP 服务：

```sh
cd pkg && python3 -m http.server 8899
```

VPS 上用 wget 从内网拉：

```sh
wget -c -P /root/pkg http://<中转机IP>:8899/warp
wget -c -P /root/pkg http://<中转机IP>:8899/shadowquic-x86_64-linux-musl
wget -c -P /root/pkg http://<中转机IP>:8899/singbox-manager.sh
sha256sum /root/pkg/*
```

拉完摘要照样要核对，防止传输截断。

## 5. 放到安装器认的路径

```sh
install -m 0755 /root/pkg/warp /usr/local/bin/warp
install -m 0755 /root/pkg/shadowquic-x86_64-linux-musl /usr/local/bin/shadowquic
install -m 0755 /root/pkg/singbox-manager.sh /usr/local/bin/singbox-manager.sh

/usr/local/bin/shadowquic -V      # 必须回 0.4.15，否则安装器后面会拒
```

不预置也行，直接跑安装器让它自己用 curl 下。预置只对 curl 也不通的环境有意义。

## 6. 装依赖并运行

`apk add` 这一步脚本不会跳过，Alpine 源必须可达：

```sh
sed -i 's|dl-cdn.alpinelinux.org|mirrors.tuna.tsinghua.edu.cn|g' /etc/apk/repositories
apk update
cd /root && sh install-warp-alpine.sh all
```

## 7. 排错

| 现象 | 原因与处理 |
|---|---|
| `wget: not found` | 先 `apk add wget ca-certificates`；脚本自己会装 curl，也可直接跑安装器 |
| 卡住无进度 | 加 `--timeout=30 --tries=5`；或换中转机方案 |
| 下载完 sha256 不符 | 传输截断或被代理改写，删掉重下；`-c` 续传如果接了坏片段，要删文件重新下 |
| `shadowquic -V` 不是 0.4.15 | 下错版本，地址里的 `v0.4.15` 别改 |
| 安装器仍去联网 | 预置路径不是 `/usr/local/bin`，或丢了执行位；离线场景别设 `SHADOWQUIC_FORCE=1` |
| 退出码 5 | 摘要或版本不匹配，脚本拒绝继续 |

## 8. 换更高的 0.4.x

脚本只钉 0.4.15，换版本要同时给版本号和可信摘要：

```sh
SHADOWQUIC_VERSION=0.4.16 SHADOWQUIC_SHA256=<64位sha256> sh /root/install-warp-alpine.sh quic
```

对应 wget 地址只改 tag：

```sh
wget -c -O shadowquic-0.4.16 \
  https://github.com/spongebob888/shadowquic/releases/download/v0.4.16/shadowquic-x86_64-linux-musl
```
