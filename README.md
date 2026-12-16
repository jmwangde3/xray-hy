# xray-hy

**v2.1.2 · 中文使用说明**　[更新记录](CHANGELOG.md) · [单文件安装脚本](install.sh)

新服务器按默认选项安装，会配置 **REALITY 直连和独立 Hysteria 2**。**WARP 默认关闭**，回车不会下载代理或注册账号。住宅 SOCKS5 和 TikTok 中继各问一次，地址留空就跳过，日后可用 `xhy profile` 补装。公开脚本不含私人账号、固定服务器地址、RTM30 计量或外部鉴权接口。

## 新服务器怎么装

用 root 登录。完整默认组合适用于 **x86_64 / arm64**，支持 Alpine 的 OpenRC 以及 Debian、Ubuntu 和 RHEL 系的 systemd。先确认云安全组放行 SSH、TCP 443、UDP 8443。需要住宅出口才放行 UDP 8444。手动启用 WARP 后，TCP 25344 只监听本机。

使用下面任意一种方式下载 `main` 的单文件。保存后再运行，可以保留终端输入。旧版 `releases/latest` 链接可能落后于主分支。

**Alpine / 有 wget 的主机**

```sh
wget -O /root/xhy-install.sh https://raw.githubusercontent.com/jmwangde3/xray-hy/main/install.sh &&
  XHY_LANG=zh sh /root/xhy-install.sh
```

**有 curl 的主机**

```sh
curl -fL https://raw.githubusercontent.com/jmwangde3/xray-hy/main/install.sh -o /root/xhy-install.sh &&
  XHY_LANG=zh sh /root/xhy-install.sh
```

首次运行缺 Bash 时会先尝试安装。若只要预检，在下载后用 `sh /root/xhy-install.sh preflight`。要保留空配置、自行添加节点，用 `sh /root/xhy-install.sh install --base`。安装后用 `xhy` 打开菜单，`xhy lang zh` 持久选择中文。

### 一路回车会怎样

| 提示 | 回车结果 | 需要改动的情况 |
|---|---|---|
| 是否安装最新版 Xray | 否，默认 `pinned`，当前为 `v26.7.28` | 重装沿用已有版本通道 |
| BBR 与内核网络优化 | 启用，尝试关闭 MPTCP | 用 `xhy check` 确认内核实际值 |
| 防火墙 | `safe`，SSH 防爆破，放行已登记的节点 | 云安全组另行设置 |
| 客户端连接地址 | 使用自动检测地址 | NAT、出口与入站 IP 不同、需要域名时自行填写 |
| 住宅 SOCKS5 | 跳过，不创建 UDP 8444 | 填 `主机:端口`，再按提示填用户名和密码。无认证可留空用户名 |
| WARP | 跳过，保持关闭 | 仅输入 `y` 或 `yes` 才同意 Cloudflare 服务条款并启用。也可安装后手动开启 |
| TikTok 中继 | 跳过 | 填 `落地 IP:端口` 和落地端 UUID。只在可信链路使用明文中继 |

**安装的结果以最后的分项清单为准。** 未通过选站、端口占用、下载或 WARP 注册失败都会影响相应功能。部分失败时返回非零，已完成的部分保留。修正后用 `xhy profile` 重试，无需重装系统或重新生成正常节点的凭证。

### 流量从哪里出去

| 入口或功能 | 服务与行为 |
|---|---|
| REALITY · TCP 443 | Xray VLESS + Vision，Chrome 指纹，TFO 关闭，按出口地区选站。每台机器生成新 UUID、密钥和 shortId |
| Hy2 · UDP 8443 | `xhy-hy2-8443`，官方独立 Hysteria 2，服务器直出 |
| 住宅 Hy2 · UDP 8444 | `xhy-hy2-8444`，端口 53 直出，其余交给住宅 SOCKS5。上游要支持你使用的传输协议 |
| WARP（可选） | 启用后使用独立 `warp-proxy`，Xray 将 `x.ai`、`grok.com` 及其子域交给 `127.0.0.1:25344` |
| TikTok 中继 | Xray 按 `geosite:tiktok` 分流。不开美国 IP 全量分流，开启 TFO，故障回落为 `block`。落地端须另行放行新入口的源 IP |

两条独立 Hy2 各用随机密码、P-256 自签证书和 `www.bing.com` SNI。接收窗口为每流 8 MiB、连接 20 MiB，空闲超时 120 秒，保活 10 秒，使用标准 BBR，忽略客户端声明带宽。两条 Hy2 均独立于 Xray，不继承它的 WARP、地理分流或拦截规则。安装完成只证明本机配置和相应启动检查通过，住宅和中继要用实际业务验证。

## 取链接和检查

```sh
xhy version
xhy list
xhy link reality 443
xhy link native 8443
xhy link native 8444                 # 仅在已配置住宅出口时使用
xhy link --qr
xhy export clash --out /root/proxies.yaml
xhy export singbox --out /root/outbounds.json
xhy check
xhy warp status
xhy relay test
```

菜单 **4** 或 `xhy link --uri` 会列出全部分享链接，`xhy link native 8443 --uri` 只输出指定的一个。已有独立服务使用 `/etc/hysteria/config.yaml` 和 `residential.yaml`、分别监听 UDP 8443 和 8444 时，脚本可只读导出。连接地址取自 REALITY 443，SNI 和指纹取自 `server.crt`。只读取入口认证，住宅上游账号不参与分享。旧版本机 HTTP 鉴权仅在路径和普通用户密码摘要都匹配时导出，无法验证会告警并跳过。该兼容逻辑不安装计量服务，不会接管外部服务或把它们加入防火墙。

新机需重新导入节点。完整链接、二维码、导出文件、备份和日志里的凭证均须保密。独立 Hy2 的 URI 同时带 `insecure=1` 和 `pinSHA256`，官方客户端跳过系统证书链并单独核对指纹。请确认导入器保留指纹。若客户端忽略指纹，改用支持指纹的客户端或显式信任证书。可参考 [Hysteria 客户端 TLS](https://v2.hysteria.network/docs/advanced/Full-Client-Config/) 和 [v2.14.0 客户端实现](https://github.com/HyNetworks/hysteria/blob/app/v2.14.0/app/cmd/client.go)。

## 已有服务器、重装和补装

- 已安装的机器无参数运行会进入菜单。`xhy install` 重装基础组件，**不会自动套用新机组合**。仅需升级脚本时执行下方更新命令。
- `xhy profile` 会尝试补齐默认入口并询问缺失的上游。已有的 REALITY 443、独立 Hy2 密码、住宅参数及中继配置保留。外部服务占用 8443/8444 时会报错，不接管它们。外部服务只参与列表与分享，不能用 `xhy del native` 删除。
- 要更换住宅供应商，可先执行 `xhy del native 8444`。确认后会停止该服务并删除对应证书和凭证。再次运行 `xhy profile` 配置新上游并重新导入新链接。
- `xhy relay status` 查看中继，`xhy relay del` 移除中继。不要把共享 UUID 发到公开场合。
- 现有节点信息不会从其他机器自动迁移。脚本不改变系统时区、swap、SSH 登录方式，也不安装流量计量服务。

## 手动管理 WARP

升级脚本不会更改已有 WARP 开关。`xhy profile` 保留已登记的启用或停用状态。需要 WARP 时使用对应命令，首次注册会由 wgcf 接受 Cloudflare 服务条款。切换分流会重启 Xray，现有 REALITY 连接可能短暂中断，独立 Hy2 不受影响。

| 命令 | 作用 |
|---|---|
| `xhy warp status` | 查看分流开关和代理运行状态 |
| `xhy warp on` | 手动开启并设置开机自启，无账号时注册 |
| `xhy warp on --reuse-account` | 用已有账号恢复分流和开机自启，无法复用时停止，不注册新账号 |
| `xhy warp test` | 启用后检查代理和出口 |
| `xhy warp off` | 撤销分流、停止代理并取消自启，保留账号、密钥和配置 |

`xhy warp del` 会删除本机账号文件、代理和配置。需要保留账号时请使用 `off`。

## REALITY 目标选择

优先使用自己管理、证书有效的 HTTPS 站点。同机部署时，让 HTTPS 服务与 REALITY 监听不同端口，避免回环。下例中的域名和端口需要替换成实际值。

```sh
xhy target check                              # 只读复核当前 REALITY 和 XHTTP + REALITY 节点
xhy target check 127.0.0.1:9443 www.example.com
xhy scan                                      # 展示至多三个候选
xhy scan --require-tfo                        # 只保留支持 TFO 的候选
xhy target                                    # 选项 3 固定目标，选项 7 挑选候选
```

- 查询不安装扫描器、不读取旧扫描结果、不写配置、不重启服务。`scan` 不再接受 CIDR。`--refresh`、`--list`、`--verify` 均实时检查名单，旧版 `--clear` 已移除。
- 自动模式复核本机已有目标及与出口国家代码相符的 `conf/targets.tsv` 条目。手动选择地区只看该地区。首次打开 `xhy target` 时才写出内嵌名单，已有文件保留。地区标签不保证站点的物理位置。
- 每个候选用一次直连 HTTPS HEAD 检查实际目的主机、端口和 SNI 证书，要求 TLS 1.3、HTTP/2 和 2xx。跳转或常见 CDN 响应头会被排除。响应头只能用来筛选，无法证明没有 CDN。按建立 TLS 连接所用总时间排序，单次结果不代表长期稳定性或代理吞吐量。
- 新建节点先使用显式 `--target`，其次复核已固定目标。当没有固定目标时自动选择通过校验的首项。显式 `--scan` 跳过固定偏好。没有合格结果时停止，不使用未通过校验的站点。手动更换已有节点的目标前请确认受影响的节点，并在 SNI 改变时同步客户端。

## 小盘主机与 SSH

`xhy preflight` 和 `xhy check` 展示内存、磁盘 swap、zRAM、时区、临时目录余量和 UDP 8443/8444 监听。Alpine 额外显示日志及 apk 缓存占用。小于 1 GiB 的根分区按 120 MiB 预检，与核心安装检查一致。脚本不自动开 zRAM、清空系统日志或安装定时清理任务。

SSH 检查只读 `sshd -T` 的端口和认证选项。远程交互优先保留当前连接端口。全局值不能代替具体用户的 Match 规则。脚本不改 SSH 密钥、端口或登录策略。

原生 Hysteria 服务与 Xray 内置 `hy2` 分开管理。新建和改端口时检查 UDP 占用。发现未登记的 UDP 8443 或 8444 正在监听时，中止切换 `strict`，保留已有规则。其他独立服务端口仍需管理员自行核对。重装时沿用已有核心通道，REALITY 和启用 REALITY 的 XHTTP 均写入 `minClientVer=0.0.0`。

## 按需添加其他节点

```sh
xhy add reality --port 9443
xhy add xhttp --port 8081 --reality
xhy add direct --port 8080 --host node.example.com
xhy add hy2 --port 9444 --sni www.bing.com
xhy help
```

`xhy add hy2` 使用 Xray 内置入站，独立服务在列表中显示为 `native`。两者不要使用同一端口。`direct` 为明文 WS，宜配合受信任的 TLS 反代。`tunnel` 还需要 Cloudflare Tunnel 令牌与回源设置。编辑和删除菜单针对 Xray 节点，独立 Hy2 用 `xhy del native 端口`。

## 更新、备份与恢复

旧版默认查 GitHub 最新 [Release](https://github.com/jmwangde3/xray-hy/releases/latest)。如果提示的版本号低于 `xhy version`，请取消。可用下面的命令从主分支更新脚本，按提示确认跨主版本升级。v2.1.1 起会拒绝版本号更低的更新包。更新前保留可回滚的副本。

```sh
XHY_INSTALL_URL=https://raw.githubusercontent.com/jmwangde3/xray-hy/main/install.sh xhy update script
xhy version
```

```sh
xhy update script             # 此版本起默认从 main 更新
xhy core status
xhy core channel pinned       # 也可选 latest 或指定版本
xhy update core               # 按选定通道更新 Xray
xhy update geodata --force    # 默认 Loyalsoldier，可加 --source official
xhy update config             # 从登记数据重建 Xray 配置
xhy snapshots
xhy backup --out /root/xhy.tgz
```

- Xray 版本通道与脚本版本分开管理。切换前请核对客户端 REALITY 兼容性和内核 MPTCP 设置。`xhy update all` 不负责更新独立 Hy2、wireproxy 或 wgcf。新装使用 [Hysteria v2.14.0](https://github.com/HyNetworks/hysteria/releases/tag/app%2Fv2.14.0)、[wireproxy v1.1.3](https://github.com/pufferffish/wireproxy/releases/tag/v1.1.3) 和 [wgcf v2.3.1](https://github.com/ViRb3/wgcf/releases/tag/v2.3.1)，下载时校验 SHA-256。
- `xhy restore /root/xhy.tgz` 与 `xhy rollback` 作用于 Xray 配置。**独立 Hy2 的 `/etc/xray-hy/native/` 与 WARP 账号目录 `/usr/local/lib/xray-hy/warp/` 需另行安全备份**。保留配置卸载后，重装基础组件并用 `xhy profile` 恢复本机服务。
- `xhy firewall strict` 会丢弃未登记的入站 TCP/UDP。切换前核对 SSH 端口、外部服务和带外控制台。用 `xhy firewall off` 移除脚本的规则。
- `xhy uninstall` 会停止本脚本管理的服务，可选择保留配置。生产机请先确认现有连接和恢复路径。

## 开发与验证

`xhy` 是仓库开发入口。修改 `lib/`、`entry/` 或 `conf/targets.tsv` 后运行 `bash build.sh` 生成 `install.sh`，再用 `bash build.sh --check` 校验一致性。`test/profile-test.sh` 用隔离目录模拟首次安装和补装，`test/real-core-test.sh` 在 Linux 使用真实核心校验配置和本机回环连接。完整离线回归入口为 `bash test/run-all.sh`。

### 版本号与发布

使用 `tools/bump-version.sh minor --note "改动摘要"` 同步版本号、更新日志与单文件。`major` 用于不兼容变更，`minor` 用于新增功能，`patch` 用于修复。可用 `xhy version` 核对语义版本和构建号。

请遵守所在地法律法规和服务商条款。项目采用 [MIT 许可证](LICENSE)。
