# Alpine 下载与排错

使用 [README 顶部的一行安装命令](README.md#install)。本页文件名为兼容旧链接而保留，无需离线预置，也不要再手动下载三个程序。

1. 在 VPS 上以 root 登录，确认 `uname -m` 为 `x86_64`，系统是 Alpine 且已运行 OpenRC。没有 wget 或系统证书时先执行 `apk add --no-cache wget ca-certificates`。
2. 只复制 README 第一段命令一次。下载或校验失败时不会替换已有脚本。若来源更新，刷新 README 获取配套摘要，不要禁用 TLS 或跳过 SHA-256。
3. 首次安装由脚本自动安装依赖、下载核验程序、生成配置并检查服务。`all` 不自动安装 sing-box 内核。升级前保留独立管理连接和配置备份。
4. 若脚本已下载、安装阶段因网络中断，恢复网络后可执行 `sh /root/install-warp-alpine.sh all` 重试；单模块使用原参数。旧版归属、端口占用与迁移见 [安装中断](README.md#exit6)。
5. [检查服务与配置客户端](README.md#offline)。NAT 机器不要把 SSH 端口当作 UDP 映射端口。
