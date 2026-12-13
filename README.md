# mihomo 一键安装与管理脚本

[![CI](https://github.com/Abcd789JK/mihomo_scripts/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/Abcd789JK/mihomo_scripts/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/Abcd789JK/mihomo_scripts?label=release)](https://github.com/Abcd789JK/mihomo_scripts/releases/latest)
[![License](https://img.shields.io/github/license/Abcd789JK/mihomo_scripts)](./LICENSE)
[![Stars](https://img.shields.io/github/stars/Abcd789JK/mihomo_scripts)](https://github.com/Abcd789JK/mihomo_scripts/stargazers)
[![Last commit](https://img.shields.io/github/last-commit/Abcd789JK/mihomo_scripts)](https://github.com/Abcd789JK/mihomo_scripts/commits/main)
[![Downloads](https://img.shields.io/github/downloads/Abcd789JK/mihomo_scripts/total)](https://github.com/Abcd789JK/mihomo_scripts/releases)
[![Language](https://img.shields.io/github/languages/top/Abcd789JK/mihomo_scripts)](https://github.com/Abcd789JK/mihomo_scripts)

---

在 Linux 服务器、软路由或容器里安装 mihomo（Clash.Meta）内核，并用交互菜单管理。默认配置启用 TUN 透明代理、fake-ip DNS 和 mrs 规则集分流，自带 zashboard 面板。装完填入机场订阅就能用。

脚本与配套文件固定从 GitHub `main` 分支获取，没有脚本通道切换。mihomo 内核另有独立的 `stable` / `alpha` 通道，与脚本来源互不影响。每次改了什么见 [CHANGELOG.md](./CHANGELOG.md)。

以 root 执行：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/Abcd789JK/mihomo_scripts/main/install.sh)
```

> 在 PVE / LXC 容器中安装前，需要先给容器直通 TUN，完整步骤与截图见 [pve-tun.md](./pve-tun.md)。

**目录**：[主要功能](#一主要功能) · [目录结构](#二目录结构) · [系统要求](#三系统要求) · [安装方式与参数](#四安装方式与参数) · [安装与升级](#五安装与升级) · [管理菜单](#六管理菜单) · [配置与使用](#七配置与使用) · [内核管理](#八内核管理) · [系统配置](#九系统配置) · [常见问题](#十常见问题) · [安全说明](#十一安全说明)

## 一、主要功能

| 能力 | 说明 |
|---|---|
| 一键安装 | 识别发行版与架构，补齐依赖，下载内核，写入 systemd / OpenRC 服务，生成配置和 zashboard 面板 |
| 开箱可用 | 默认 TUN + fake-ip DNS + mrs 规则集分流。国内域名与节点域名分别解析 |
| 交互式管理 | `mihomo` 命令进入菜单：重装、更新内核、卸载、启停服务、切换通道、配置管理等 |
| 内核双通道 | mihomo 内核可选 `stable` 正式版与 `alpha` 测试版，与脚本发布来源无关 |
| 国内可用 | 网络受限时改用镜像与备用地址取脚本和内核 |

---

## 二、目录结构

```text
mihomo_scripts/
├── .github/
│   ├── ISSUE_TEMPLATE/
│   │   └── bug_report.yml           # Bug 报告模板
│   ├── workflows/
│   │   ├── ci.yml                   # CI：smoke 静态自检 + ShellCheck
│   │   └── release.yml              # 推送 main 且版本升高时发布 Release
│   └── pull_request_template.md     # PR 模板
├── tests/
│   └── smoke.sh                     # 结构 / 语法 / 行尾 / 版本一致性自检
├── .editorconfig                    # 编辑器统一 UTF-8 + LF
├── .gitattributes                   # 强制 LF，避免 CRLF 破坏 shebang
├── .gitignore                       # 忽略凭据、本机配置与运行期产物
├── CHANGELOG.md                     # 版本更新日志
├── LICENSE                          # MIT
├── README.md
├── config.yaml                      # 默认配置模板（不含订阅）
├── install.sh                       # 一键安装脚本
├── mihomo.openrc                    # OpenRC 服务脚本
├── mihomo.service                   # systemd 单元
├── mihomo.sh                        # 交互管理脚本
└── pve-tun.md                       # PVE / LXC 开启 TUN 图文教程
```

**安装后的运行时目录**

| 路径 | 内容 |
|---|---|
| `/root/mihomo/mihomo` | 内核二进制 |
| `/root/mihomo/config.yaml` | 运行配置，权限 `600`，面板密钥写在里面 |
| `/root/mihomo/config.yaml.bak` | 最近一次修改前的配置备份（固定覆盖同一份） |
| `/root/mihomo/ui/` | zashboard 面板静态文件 |
| `/root/mihomo/version.txt` | 当前内核版本 |
| `/usr/bin/mihomo` | 交互菜单入口 |
| `/usr/bin/mihomo.bak` | 脚本更新前的旧版菜单备份 |

---

## 三、系统要求

### 系统与权限

需要 **root 权限**，支持 x86_64 / i686 / aarch64 / armv7l / s390x。

支持的发行版：Debian/Ubuntu 系（含 Mint、Kali、Armbian）、Fedora/RHEL/CentOS/Rocky/Alma/Amazon Linux、Arch/Manjaro/EndeavourOS、Alpine、openSUSE/SLES。其中 Debian/Ubuntu 验证最充分，建议优先选用。未识别的发行版会跳过依赖安装，工具齐全时仍可继续。

### 运行前必须自备

这三项安装器不会代为准备，缺任意一项都无法完成安装：

| 前提 | 说明 |
|---|---|
| root 权限 | 需要写入 `/usr/bin`、系统服务与 `sysctl` |
| Bash | 脚本使用 `pipefail`、`[[ ]]` 与进程替换，`dash` / `sh` 无法运行。Alpine 默认只有 busybox sh |
| `curl` 或 `wget` | 二者有其一即可，脚本不会代装 |

Alpine 先补上 Bash 与下载器（该命令只适用于 Alpine 的 `apk`）：

```bash
apk add --no-cache bash curl
```

### 安装器自动安装的依赖

`unzip`、`gzip`、`jq`、`ca-certificates`，并按需补 `tzdata`（openSUSE 包名为 `timezone`）与 `iproute2`（仅当自带 `ip` 不支持 `-o` 输出时）。

未识别包管理器时会跳过这一步并给出提示，需要自行确认 `curl` 或 `wget`、`unzip`、`gzip`、`jq`、`iproute2` 均已就绪。

### OpenRC 的日志前提

Alpine 等 OpenRC 系统靠 syslog 保存内核日志，需要 syslog 服务在运行（`rc-service syslog status` 确认，未启用时执行 `rc-update add syslog boot && rc-service syslog start`）。systemd 系统由 journald 负责，无需额外准备。

### TUN 与内核参数

默认配置启用 TUN 透明代理（`stack: mixed`），需要内核提供 `/dev/net/tun`。`tun.auto-redirect` 还依赖 nftables。安装器会检查这两项并在缺失时给出警告：

- 没有 `/dev/net/tun`：TUN 不可用，透明代理失效，但 `7890` 端口代理仍可正常使用。
- 没有 nftables：服务会因 `auto-redirect` 启动失败，装好 `nftables` 或把该项改为 `false` 即可。

IP 转发由安装器写入独占文件 `/etc/sysctl.d/99-mihomo-forward.conf`（`net.ipv4.ip_forward`、`net.ipv6.conf.all.forwarding`，并设 `accept_ra=2` 避免靠 SLAAC 自动拿 IPv6 地址的机器重启后丢地址），无需手工开启。

### PVE / LXC 容器

容器默认看不到 `/dev/net/tun`，必须先直通。可用方式取决于 PVE 版本：8.2 及以上可用面板的「直通设备」，8.1 用命令行 `pct set`，7.x 与 8.0 需手动编辑容器配置文件。

**完整的操作步骤、命令、版本差异与截图见 [pve-tun.md](./pve-tun.md)。** 直通后在容器内执行 `ls -l /dev/net/tun` 确认设备存在。

---

## 四、安装方式与参数

顶部那条管道命令适用于绝大多数场景。其余方式只是同一脚本的不同取法。脚本与配套文件固定取自 `main` 分支，不提供其他脚本通道，也不接受位置参数。

<details>
<summary>其他安装方式：先下载再执行 / 国内镜像</summary>

先下载再执行，便于先核对源码：

```bash
curl -fsSL -o install.sh https://raw.githubusercontent.com/Abcd789JK/mihomo_scripts/main/install.sh
bash install.sh
```

国内网络走 jsDelivr 镜像，只替换下载地址，脚本来源仍是 `main` 分支：

```bash
bash <(curl -fsSL https://cdn.jsdelivr.net/gh/Abcd789JK/mihomo_scripts@main/install.sh)
```

</details>

**命令行参数**

| 参数 | 作用 |
|---|---|
| `-h` / `--help` | 显示帮助 |
| `-v` / `--version` | 显示安装器版本 |
| `--channel stable` / `--channel alpha` | 选择 mihomo 内核通道，也支持 `--channel=alpha` 写法 |

其余参数一律报错退出（退出码 `2`）。`--channel` 只决定内核版本，不影响脚本来源。

---

## 五、安装与升级

### 安装过程

安装器按固定顺序推进：检测系统环境 → 检测网络连通性 → 安装运行依赖 → 检查 IP 转发 → 检测系统架构 → 下载内核 → 安装系统服务 → 安装管理面板 → 安装管理脚本 → 写入配置。关键步骤失败会报错并停止。管理面板下载失败只告警，不影响内核运行。

交互安装过程中会询问三件事（管道 / 非交互安装取默认值，其中订阅一项默认 `n`，即只装默认配置）：

| 询问 | 说明 |
|---|---|
| 内核通道 | 未给 `--channel` 时询问。全新安装默认 `stable`，覆盖安装默认沿用当前通道。`alpha` 为抢先版内核，与脚本来源无关 |
| 面板密钥 | 默认启用。首次安装本地生成随机密钥并写入配置，覆盖安装沿用原密钥。关闭后面板无鉴权，只适合完全隔离的内网 |
| 是否添加机场订阅 | 可以选 `n` 只装默认配置，之后用菜单 10 补上。非交互安装无法输入订阅，一律按 `n` 处理 |

安装成功后会删除本次落地的 `install.sh`。以下情况会保留：管道执行（`bash <(curl ...)`，本来就没有落地文件）、在仓库源码目录内运行（同目录存在 `mihomo.sh`）、安装失败便于重试。

### 安装结果

| 项目 | 路径 / 值 |
|---|---|
| 安装目录 / 配置 | `/root/mihomo/`（配置为 `/root/mihomo/config.yaml`） |
| 命令入口 | `/usr/bin/mihomo` |
| 服务 | `/etc/systemd/system/mihomo.service` 或 `/etc/init.d/mihomo` |
| 转发参数 | `/etc/sysctl.d/99-mihomo-forward.conf` |
| 面板 | `http://<本机 IP>:9090/ui`（地址与密钥在安装结束的横幅里打印） |

装完直接执行 `mihomo`，进入菜单 **10 配置管理 → 1 新增机场订阅** 填入订阅链接即可。

### 覆盖安装

已有安装时重跑安装命令、或用菜单 **1 安装 mihomo** 重装，走的都是同一套安装器：目录原地覆盖，重装后无需重新输入订阅。

交互模式下先问「继续将覆盖安装」与「是否保留现有订阅与配置」，确认后行为如下：

- 选保留：现有 `config.yaml` 先备份为 `config.yaml.bak`，**只保留机场订阅段**（`proxy-providers`）与面板密钥，其余配置项恢复成默认配置。过程中仍会询问是否启用面板密钥，沿用原密钥，选禁用则移除密钥。
- 选不保留：按全新安装处理，直接覆盖，不生成备份。
- 自定义过的端口、DNS、规则、代理组不会保留，需要的话请另外保存一份 `config.yaml`。

### 卸载

菜单 **3 卸载 mihomo** 会停止服务、取消自启，并删除服务单元、`/root/mihomo/`（含早期版本重装留下的 `/root/mihomo.old`）和转发参数文件 `/etc/sysctl.d/99-mihomo-forward.conf`。旧版本残留的脚本日志文件也会清理。旧版本写过的 `/etc/sysctl.d/99-ip-forward.conf` 只删除脚本写入的那两行转发设置，文件里其他内容保留，删空才删文件。

卸载前会单独询问是否保留订阅配置，选保留则复制到 `/root/mihomo-config.yaml.bak`，重装后可以取回里面的订阅链接。`/usr/bin/mihomo` 不会随卸载删除，卸载结束时会打印删除命令。

### 脚本更新（菜单 12）

管理脚本与内核分开更新：菜单 12 替换的是 `/usr/bin/mihomo` 这个菜单程序，菜单 2 / 9 换的是内核二进制。升级脚本不会重启服务，也不会改动 `config.yaml` 与订阅。

操作步骤：

1. 以 root 身份执行 `mihomo`，在菜单里输入 `12`。
2. 脚本先锁定 `main` 分支的具体提交，把候选脚本下载到临时目录，再做语法校验与版本比对。
3. 出现「发现新版本：`x.y.z`（当前 `a.b.c`）」后询问 `是否更新管理脚本？(y/N)`，默认 `N`，输入 `y` 回车继续。
4. 原脚本备份为 `/usr/bin/mihomo.bak`，替换后再次复核版本号，成功时提示 `管理脚本已更新：a.b.c -> x.y.z`。
5. 3 秒后用新版本重新进入菜单，不用退出重开。

| 情况 | 脚本行为 |
|---|---|
| 已是最新版本 | 提示当前已是最新版本，不写入任何文件 |
| 远端版本低于本地 | 拒绝降级并说明原因，避免镜像缓存或远端回退把脚本换成旧版 |
| 下载失败、语法或版本校验不通过 | 中止更新，`/usr/bin/mihomo` 保持原样 |
| 替换后复核失败 | 回滚到 `mihomo.bak`，并打印手动恢复命令 |

新版菜单运行异常时手动回滚：`cp -f /usr/bin/mihomo.bak /usr/bin/mihomo`。写入 `/usr/bin` 必须在 root 下运行。网络不通时先按「系统配置」换源或改用镜像，也可以直接重跑安装命令。

**几种更新方式的区别**

| 想做的事 | 用什么 | 影响范围 |
|---|---|---|
| 升级菜单脚本 | 菜单 12 | 只替换 `/usr/bin/mihomo` |
| 升级内核到当前内核通道的最新版 | 菜单 2 | 只替换内核二进制，服务会重启 |
| 在 `stable` / `alpha` 内核之间切换 | 菜单 9 | 只替换内核二进制，服务会重启 |

---

## 六、管理菜单

安装完成后执行 `mihomo` 进入交互菜单，**脚本不提供命令行子命令**，带任何参数运行都会报错退出。

| 菜单项 | 功能 |
|---|---|
| 1 | 安装 mihomo（原地重装；可选保留并备份现有订阅与面板密钥） |
| 2 | 更新 mihomo（把内核更新到当前内核通道的最新版） |
| 3 | 卸载 mihomo（可选把订阅配置保留到 `/root/mihomo-config.yaml.bak`） |
| 4 / 5 / 6 | 启动 / 停止 / 重启 mihomo |
| 7 / 8 | 启用 / 禁用开机自启 |
| 9 | 切换内核通道（内核 `stable` ↔ `alpha`） |
| 10 | 配置管理 |
| 12 | 更新脚本 |
| 0 或 q | 退出脚本 |

菜单 11 原为「查看日志」，已在 2.6.10 移除，其余编号保持不变。日志查看方式见下文「服务与日志」。

菜单 10 的二级选项：**1** 新增机场订阅、**2** 修改机场订阅、**3** 删除机场订阅、**4** 重置配置文件、**5** 面板密钥（启用 / 禁用 / 更换）。

### 状态区

菜单页头显示脚本名称与版本（`vX.Y.Z`），版本号只在这里出现一次。状态区按三组排列：

| 分组 | 字段 |
|---|---|
| 系统运行 | 安装状态、运行状态、开机自启、当前系统 |
| 版本更新 | 内核版本、内核通道、脚本更新时间 |
| 网络访问 | 本机IPv4、本机IPv6、面板地址 |

- **内核版本**取自 `/root/mihomo/version.txt`。**内核通道**据此判定，显示「正式版（stable）」或「测试版（alpha）」，stable 绿色、alpha 黄色、未安装或未知灰色。
- **脚本更新时间**取自 `/usr/bin/mihomo` 文件头的 `# date` 字段，表示这份管理脚本的更新时间，与内核版本、当前系统时间都无关。
- 运行状态只有 systemd 明确报 `failed` 才显示红色「异常」，正常停止是灰色「已停止」。
- 面板地址的 URL 用亮青色显示。未安装时显示灰色「未安装」。IPv4 / IPv6 取不到时显示灰色「无」。

### 管理面板

浏览器打开 `http://<本机 IP>:9090/ui`，用安装结束时打印的密钥登录。面板里可以切换代理组、查看连接与规则命中、刷新订阅、测速。

### 服务与日志

脚本启动时自适应 init 系统。检测到 `systemctl` 走 systemd，检测到 `rc-service` + `rc-update` 走 OpenRC，两者都没有则判定为不受支持。菜单 4–9 在两种 init 下都能用，只是底层命令不同：

| 操作 | systemd（Debian / Ubuntu / Fedora / Arch 等） | OpenRC（Alpine） |
|---|---|---|
| 启动 / 停止 / 重启 | `systemctl start\|stop\|restart mihomo` | `rc-service mihomo start\|stop\|restart` |
| 开机自启 | `systemctl enable\|disable mihomo` | `rc-update add mihomo default` / `rc-update del mihomo` |
| 查看状态 | `systemctl status mihomo` | `rc-service mihomo status` |

**两种 init 的日志来源不同：**

- systemd：内核输出由 journald 收集，用 `journalctl` 查看。
- OpenRC：内核输出由 `mihomo.openrc` 的 `output_logger` / `error_logger` 转发到 syslog，按 `mihomo` 标签过滤。`supervise-daemon` 本身不捕获子进程输出，不转发到 syslog 就一条日志都不会产生。

手动查看：

```bash
journalctl -u mihomo -o cat -f            # systemd：实时跟踪
journalctl -u mihomo -n 50                # systemd：最近 50 行，排查启动失败
logread -f | grep -i mihomo               # OpenRC：实时跟踪
logread | grep -i mihomo | tail -n 50     # OpenRC：最近 50 行
```

**OpenRC 的附加前提是 syslog 服务在运行**：Alpine 默认的 busybox syslogd 就够用，用 `rc-service syslog status` 确认。精简镜像里可能没启用，需要 `rc-update add syslog boot && rc-service syslog start`。syslog 没跑时 `logread` 读不到日志。

管理脚本自身**不写日志文件**：操作结果与失败原因都直接打印在屏幕上，排障时看的是上面这些内核日志，脚本自己的输出不会混进去。启动失败的提示按 init 系统区分。systemd 是 `journalctl -u mihomo -n 50`，OpenRC 是 `logread | grep -i mihomo`。

从旧版升级上来的 OpenRC 环境，`/etc/init.d/mihomo` 仍是旧文件（没有转发配置），需要重跑安装命令或菜单 1 覆盖安装才会产生日志。

---

## 七、配置与使用

### 默认配置

配置文件在 `/root/mihomo/config.yaml`，权限 `600`。默认值：

| 配置项 | 默认值 | 说明 |
|---|---|---|
| `mixed-port` | `7890` | HTTP / SOCKS5 混合端口，不鉴权，建议只在内网开放 |
| `allow-lan` | `true` | 允许局域网设备通过本机代理 |
| `external-controller` | `0.0.0.0:9090` | 面板与 API 监听地址，密钥由安装器生成并注入 |
| `external-ui` | `ui` | 面板静态目录，对应 `/root/mihomo/ui` |
| `tun.enable` | `true` | TUN 透明代理，`stack: mixed` |
| `tun.auto-route` / `auto-redirect` | `true` | 自动接管路由 / 自动写入 nftables 重定向规则 |
| `dns.enhanced-mode` | `fake-ip` | fake-ip 模式，`ipv6: false` |
| `rule-providers` | mrs | 规则集取自 meta-rules-dat，按域名与 IP 分流。经「默认」组下载，国内直连 GitHub 失败时可借节点获取 |

脚本默认只启用 TUN，不提供 TProxy 模式切换。确实需要 TProxy 时请自行编写 nftables 规则并修改配置，这部分不在本项目支持范围内。

### 机场订阅

订阅通过菜单写入 `proxy-providers` 段，编号从 `provider_01` 依次排列，每条包含 `url`、`type: http`、`interval: 86400`、`health-check`，并用机场名称作为节点名前缀（`[机场名]`）：

```yaml
proxy-providers:
  provider_01:
    url: "https://example.com/subscribe?token=xxx"
    type: http
    interval: 86400
    health-check: {enable: true, url: "https://www.gstatic.com/generate_204", interval: 300}
    override:
      additional-prefix: "[机场1]"
```

订阅不能全部删除，至少保留一个。订阅链接必须是 Clash / mihomo 兼容的 YAML，`base64` 之类的通用订阅不能直接使用。

### 修改与生效

- 所有写操作（新增 / 修改 / 删除订阅、重置配置、更换密钥）都先备份为 `config.yaml.bak`，写入后校验并重启服务。校验或重启失败时回滚到该备份。
- **重置配置文件**（菜单 10 → 4）用仓库里的默认配置覆盖当前配置，订阅需要重新添加，面板密钥会重新生成，原配置保留在 `config.yaml.bak`。
- 手改 `config.yaml` 后建议先校验再重启，避免把语法错误带进运行态：

```bash
/root/mihomo/mihomo -d /root/mihomo -t -f /root/mihomo/config.yaml   # 语法校验（-d 指定工作目录，避免在 ~/.config 下残留缓存）
systemctl restart mihomo                             # 或菜单 6
```

### 面板密钥

密钥写在 `external-controller` 的 `secret` 字段，安装结束时在屏幕上打印一次，不会写进日志。之后在菜单 **10 → 5** 可以查看当前密钥，或启用、禁用、重新生成，改动后需要重新登录面板。禁用密钥时脚本会提示监听范围，`mixed-port` 7890 始终不受密钥保护。

---

## 八、内核管理

### 内核通道

mihomo 内核有两条通道，与脚本发布来源无关：

| 通道 | 含义 |
|---|---|
| `stable` | 正式版内核，默认选择 |
| `alpha` | 测试版内核，版本号形如 `alpha-<哈希>`，可能出现不稳定 |

脚本自身没有通道概念，安装、重装与自更新一律取自 `main` 分支。

### 安装时指定通道

```bash
bash install.sh --channel stable   # 正式版内核（默认）
bash install.sh --channel alpha    # 测试版内核
```

未指定 `--channel` 时，交互安装会询问，非交互安装取默认值。默认值是全新安装为 `stable`，覆盖安装沿用当前已装内核的通道（当前是 alpha 就继续 alpha），不会悄悄换回正式版。

### 更新与切换

| 操作 | 入口 | 说明 |
|---|---|---|
| 更新到当前通道的最新版 | 菜单 2 | 只替换内核二进制并重启服务，不影响配置 |
| 切换通道 | 菜单 9 | 选择 `stable` 或 `alpha` 后下载对应内核。已在该通道时会提示无需重复操作 |

### 版本号

脚本版本为三段式 SemVer `X.Y.Z`，菜单页头显示时加 `v` 前缀，以页头为准，本文不重复维护具体数字。内核版本单独记录在 `/root/mihomo/version.txt`，并在状态区「内核版本」中显示。

---

## 九、系统配置

### IP 转发

安装器会写入独占文件 `/etc/sysctl.d/99-mihomo-forward.conf`，开启 `net.ipv4.ip_forward` 与 `net.ipv6.conf.all.forwarding` 并设 `accept_ra=2`。卸载时该文件一并删除。如需保留，请在卸载后自行恢复。旧版本写过的通用名文件 `/etc/sysctl.d/99-ip-forward.conf` 卸载时只删除脚本写入的那两行，文件里其他内容保留，删空才删文件。

### 系统准备（可选）

脚本本身会补齐依赖并自带镜像回退，只有在系统源不可用、或拉取脚本超时时才需要先做下面几步。

<details>
<summary>展开：各发行版的换源、更新与基础工具</summary>

**Debian 12 / 13（清华源，装 13 时把下面四行的 `bookworm` 全部换成 `trixie`）**

```bash
cat > /etc/apt/sources.list <<'EOF'
deb https://mirrors.tuna.tsinghua.edu.cn/debian/ bookworm main contrib non-free non-free-firmware
deb https://mirrors.tuna.tsinghua.edu.cn/debian/ bookworm-updates main contrib non-free non-free-firmware
deb https://mirrors.tuna.tsinghua.edu.cn/debian/ bookworm-backports main contrib non-free non-free-firmware
deb https://mirrors.tuna.tsinghua.edu.cn/debian-security bookworm-security main contrib non-free non-free-firmware
EOF
apt update && apt full-upgrade -y
apt install -y curl git wget nano
```

**Ubuntu 24.04（清华源，deb822 格式）**

```bash
cat > /etc/apt/sources.list.d/ubuntu.sources <<'EOF'
Types: deb
URIs: https://mirrors.tuna.tsinghua.edu.cn/ubuntu/
Suites: noble noble-updates noble-backports
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg

Types: deb
URIs: https://mirrors.tuna.tsinghua.edu.cn/ubuntu/
Suites: noble-security
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
EOF
apt update && apt full-upgrade -y
apt install -y curl git wget nano
```

24.04 之前的版本仍写 `/etc/apt/sources.list`：把 `noble` 换成 `jammy`，并把上面的 `Types/URIs/...` 还原为 `deb <镜像地址> jammy main restricted universe multiverse` 形式。

**Fedora**

```bash
sed -e 's|^metalink=|#metalink=|g' \
    -e 's|^#baseurl=http://download.example/pub/fedora/linux|baseurl=https://mirrors.tuna.tsinghua.edu.cn/fedora|g' \
    -i.bak /etc/yum.repos.d/fedora.repo /etc/yum.repos.d/fedora-updates.repo
dnf upgrade --refresh -y
dnf install -y curl git wget nano bash
```

**Alpine**

```bash
sed -i 's/dl-cdn.alpinelinux.org/mirrors.tuna.tsinghua.edu.cn/g' /etc/apk/repositories
apk update && apk upgrade
apk add curl git wget nano bash
```

**Arch**

```bash
pacman -S --noconfirm reflector && \
  reflector --country China --age 6 --protocol https --sort rate --save /etc/pacman.d/mirrorlist && \
  pacman -Syyu --noconfirm
pacman -S --noconfirm curl git wget nano bash
```

Arch 若报 PGP 签名错误，依次执行 `pacman-key --init`、`pacman-key --populate archlinux`、`pacman -Syu --noconfirm`。

</details>

### root 远程登录（可选）

PVE 容器默认关闭 root 密码登录，需要 SSH 登录时按对应发行版执行：

<details>
<summary>展开：各发行版开启 root 密码登录</summary>

**Debian / Ubuntu**

```bash
apt install -y openssh-server && \
sed -i 's/^#\?PermitRootLogin.*/PermitRootLogin yes/' /etc/ssh/sshd_config && \
sed -i 's/^#\?PasswordAuthentication.*/PasswordAuthentication yes/' /etc/ssh/sshd_config && \
systemctl enable --now ssh
```

**Fedora / RHEL 系**

```bash
dnf install -y openssh-server && \
sed -i 's/^#\?PermitRootLogin.*/PermitRootLogin yes/' /etc/ssh/sshd_config && \
sed -i 's/^#\?PasswordAuthentication.*/PasswordAuthentication yes/' /etc/ssh/sshd_config && \
systemctl enable --now sshd
```

**Alpine**

```bash
apk add --no-cache openssh && \
mkdir -p /etc/ssh && ssh-keygen -A && \
sed -i 's/^#\?PermitRootLogin .*/PermitRootLogin yes/' /etc/ssh/sshd_config && \
sed -i 's/^#\?PasswordAuthentication .*/PasswordAuthentication yes/' /etc/ssh/sshd_config && \
rc-update add sshd && \
rc-service sshd restart
```

**Arch**

```bash
pacman -Sy --noconfirm openssh && \
ssh-keygen -A && \
sed -i 's/^#\?PermitRootLogin .*/PermitRootLogin yes/' /etc/ssh/sshd_config && \
sed -i 's/^#\?PasswordAuthentication .*/PasswordAuthentication yes/' /etc/ssh/sshd_config && \
systemctl enable --now sshd
```

</details>

> 以上改的是 `sshd_config` 的全局登录策略。只在受控内网开启，用完建议改回密钥登录（`PermitRootLogin prohibit-password`）。

---

## 十、常见问题

**服务启动失败，日志提到 nftables 或 `auto-redirect`**

装 `nftables`（`apt install -y nftables`），或把配置里的 `tun.auto-redirect` 改为 `false` 后重启服务。TUN 仍靠 `auto-route` 工作，只是少了自动重定向规则。

**容器里没有 `/dev/net/tun`**

按 [pve-tun.md](./pve-tun.md) 给 LXC 直通设备。直通不可行时 TUN 会失效，但 `mixed-port` 7890 仍可用：把这台机器当作 HTTP/SOCKS5 代理使用即可。

**面板打不开**

地址必须以 `/ui` 结尾（`http://<IP>:9090/ui`）。确认防火墙或云安全组放行 9090。提示需要密钥时，密钥在安装结束的横幅里，或到菜单 10 → 5 查看 / 更换。只想本机访问就把 `external-controller` 改成 `127.0.0.1:9090`。

**7890 端口被外部扫到**

`mixed-port` 没有鉴权，只能用防火墙限制来源。不需要局域网代理时把 `allow-lan` 关闭。

**安装命令 404 或 raw 拉不下来**

换 jsDelivr 镜像，或在原地址前加 `https://gh-proxy.com/` 或 `https://github.boki.moe/` 前缀。这两个也是脚本内置的备用镜像。脚本地址固定使用 `main` 分支，不接受任何位置参数。

**执行完 `install.sh` 文件不见了**

安装成功后脚本会删除自身，属预期行为。管道执行、在仓库源码目录内运行、以及安装失败时都会保留文件。

**覆盖安装后自定义端口、规则都没了**

覆盖安装只保留机场订阅段与面板密钥，其余配置项恢复默认。需要保留的自定义项请先备份 `config.yaml`，装完再合回去。

**添加订阅后没有节点**

订阅必须是 Clash / mihomo 兼容的 YAML，`base64` 之类的通用订阅不行。先在浏览器直接打开链接确认能下载到内容，再检查面板里对应的 `provider` 是否刷新成功。

**日志时间与本地时间不一致**

先补时区数据，再按服务器实际所在地设置时区（下面用 `Asia/Shanghai` 举例，请先用第一条命令查出自己的时区）：

```bash
timedatectl list-timezones
```

```bash
# Debian / Ubuntu
apt install -y tzdata && timedatectl set-timezone Asia/Shanghai
```

Alpine 没有 `timedatectl`，改用软链接：

```bash
apk add --no-cache tzdata && \
  ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime && \
  echo "Asia/Shanghai" > /etc/timezone
```

**Alpine 上 `systemctl` 不存在**

Alpine 用 OpenRC：服务操作走 `rc-service mihomo start|stop|restart`，自启用 `rc-update add mihomo default`，日志用 `logread | grep -i mihomo` 查看（需要 syslog 服务在运行）。

---

## 十一、安全说明

**仓库与忽略规则**

- 仓库里不含任何订阅地址、节点信息或凭据。根目录的 `config.yaml` 是**不含订阅的默认模板**，被 `.gitignore` 显式例外放行，必须随脚本分发。
- `.gitignore` 会挡住：`.env` / `.env.*` / `*.env`、`config.yaml` / `config.yml` / `config.json` / `config*.yaml` / `config*.yml` / `*.config.yaml` / `*.config.yml`（根目录模板与 `*.example.*` 除外）、订阅与节点文件（`*.sub`、`subscription*`、`subscribe*`、`nodes.*`）、证书私钥（`*.pem`、`*.key`、`*.crt`、`*.p12`、`id_rsa*` 等）、日志备份与编辑器产物。
- 忽略规则只作用于**尚未被 Git 跟踪**的文件。已经 `git add` 过的文件不会因为新增规则移出版本控制，提交前仍需自行确认。
- 目标机上 `/root/mihomo/config.yaml` 里的订阅链接与面板密钥不在本仓库范围内，需要你自行保管。分享配置或截图前请先脱敏。

**运行风险**

- 脚本会修改系统服务与 `sysctl` 参数，**执行前请阅读源码**，尤其是 `install.sh` 的依赖安装与服务写入部分。
- 管理面板默认监听 `0.0.0.0:9090`，请保留密钥鉴权，或用防火墙限制来源。`mixed-port` 7890 不鉴权，同样不要直接暴露在公网。
- 卸载会删除 `/root/mihomo/` 下的配置与订阅，操作前先确认是否需要保留订阅配置。
- 本项目仅用于学习与自建网络环境，请遵守所在地区的法律法规。

本项目以 [MIT](./LICENSE) 协议开源，© `Abcd789JK`。