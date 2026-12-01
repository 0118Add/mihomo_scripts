# 更新日志

格式参考 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，版本号遵循 [语义化版本](https://semver.org/lang/zh-CN/)。

约定：脚本与配套文件固定从 GitHub `main` 分支获取，版本号为三段式 `X.Y.Z`；mihomo 内核另有独立的 `stable` / `alpha` 通道，与脚本发布来源无关。条目按「新增 / 变更 / 修复 / 移除 / 安全 / 测试」分类，只写用户可感知的变化。

## [2.6.7] - 2026-12-01

### 变更

- `mihomo` 状态界面的「面板地址」URL 改为亮青色显示，更易辨认；标签颜色、URL 内容与获取逻辑不变，不加粗、不加下划线。

### 测试

- 发布工作流改为推送 `main` 后自动比较前后提交的 `SCRIPT_VERSION`，仅版本升高时创建 Tag 与 Release；本地端到端测试通过。
- Bash 语法检查通过。
- ShellCheck 检查通过。
- 冒烟测试通过。

## [2.6.6] - 2026-12-01

### 修复

- 状态标签统一配色：`[INFO]` 由青色改为蓝色，与 `[ OK ]` 绿色、`[WARN]` 黄色、`[ERROR]` 红色保持一致；颜色只作用于标签本身，其后的提示文字保持默认色，`NO_COLOR`、非彩色终端与 `TERM=dumb` 下的行为不变。
- 修复安装时内核通道提示重复显示英文代号：`[INFO] 已选择：正式版（stable）（stable）` 改为 `[INFO] 已选择：正式版（stable）`，`stable` 与 `alpha` 两个通道均只出现一次，通道选择与下载逻辑不变。
- 重写未启用面板密钥时的安全警告：明确区分「监听 0.0.0.0:9090（所有 IPv4 网卡）」与「实际公网可访问性取决于防火墙、安全组及网络路由」，不再把 `0.0.0.0` 描述为公网必然可直连；IPv6 通配 `::` 单独标注为所有 IPv6 网卡，具体监听地址标注为仅该地址。

### 测试

- Bash 语法检查通过。
- ShellCheck 检查通过。
- 冒烟测试通过。

## [2.6.5] - 2026-11-29

### 变更

- 默认配置模板由 `mihomo.yaml` 改名为 `config.yaml`，与安装后的运行配置文件同名，命名更直观。
- `install.sh` / `mihomo.sh` 的 `CONFIG_URL` 同步指向 `config.yaml`，安装与重置配置仍从 `main` 分支下载该模板。
- `.gitattributes`、`README.md`、`tests/smoke.sh` 中的文件名引用同步更新；`.gitignore` 增加根目录模板例外，继续忽略其他目录含订阅信息的同名文件。

### 测试

- Bash 语法检查通过。
- ShellCheck 检查通过。
- 冒烟测试通过。

## [2.6.4] - 2026-11-29

**安装与脚本自更新统一固定使用 `main`，不再提供脚本发布通道；mihomo 内核 `stable` / `alpha` 通道保持不变。**

### 移除

- 移除 2.6.0 引入的脚本发布通道：`install.sh` 的通道位置参数、`main|beta` 通道校验、`/beta/install.sh` 安装示例与对应帮助说明，安装来源固定为 GitHub `main` 分支。
- `mihomo.sh` 的脚本通道选择、`channel.txt` 读写与自更新分支动态选择一并移除；自更新固定取 `main`（仍先锁定具体 commit 再下载）。
- 两个脚本删除 `RELEASE_CHANNEL` / `RELEASE_FILE` / `REPO_RAW` 运行期派生等通道变量，以及 `valid_release_channel` / `apply_release_channel` / `read_release_channel` / `save_release_channel` 等函数；资源地址改为由固定 `REPO_RAW=.../main` 派生。
- 同步清理 `README.md`、`PVE_TUN.md`、Issue / PR 模板、CI 分支触发与 `tests/smoke.sh` 中的通道说明与测试；CI 仅在 `main` 上触发。

### 变更

- `tests/smoke.sh` 的通道检查改为验证「固定 `main`、无脚本通道残留、内核 `stable` / `alpha` 保留」，不再校验通道读写与预发布版本比较。
- 版本号由 `2.6.3` 递增为 `2.6.4`，两脚本文件头 `# ver` 与 `readonly SCRIPT_VERSION` 同步。
- 旧版安装遗留的 `/root/mihomo/channel.txt` 不再被读取，残留不会影响运行；订阅、面板密钥与运行配置不受影响。

## [2.6.3] - 2026-11-28

**重装改为原地覆盖并可选择备份配置；移除管理脚本的日志文件；修复回滚与订阅编号处理。**

### 变更

- 菜单 1 重装不再把 `/root/mihomo` 暂存为 `/root/mihomo.old`，改为原地覆盖，由安装器询问是否保留现有订阅与配置（保留则先备份 `config.yaml`），重装后无需重新输入订阅。
- `mihomo.sh` 不再写 `/var/log/mihomo.log`：日志只输出到 stderr，内核日志仍由 `journalctl` / `logread` 提供，脚本输出与内核日志不再混在一起。
- 文档：`README_CN.md` 改名为 `PVE_TUN.md` 并在 README 顶部加入跳转；两个变更日志合并为本文件。

### 修复

- 回滚路径（二进制与配置）改为受保护写法：复制失败时打印可手动执行的恢复命令，不再让 `set -e` 在回滚途中退出而留下「提示已回滚、实际未回滚」的状态；新增 `rollback_binary` / `rollback_config` 共用函数。
- 覆盖安装替换二进制后按现有配置重启一次，后续步骤失败时不会把机器留在停服状态。
- 订阅编号识别不再依赖固定缩进：`provider_key` 按编号数值匹配，4 空格缩进或 `provider_1:` 未补零的手工配置也能修改和删除；修改订阅时保留原有缩进层级。
- `inject_providers` 增加重复键校验：同名 provider 直接拒绝，不再写出两份互相覆盖的键。
- `install.sh --channel=`（空值）按缺参报错，不再静默当作未指定。

### 移除

- 管理脚本的日志文件功能：`/var/log/mihomo.log`、`log_trim`、`log_append`、`log_clean` 及相关常量；卸载时顺带清理旧版本留下的日志文件。
- `升级日志.md`：内容并入本文件。

## [2.6.0] - 2026-11-27

### 新增

- 新安装默认启用 TUN 透明代理、fake-ip DNS 与 mrs 规则集分流，附带 zashboard 面板，装完只需添加机场订阅。
- 国内网络自动改用镜像与备用地址获取脚本、内核与版本信息。

### 变更

- 安装脚本与配套文件移到仓库根目录，旧路径不再发布，旧版安装需按新地址重装一次。
- 覆盖安装保留机场订阅与面板密钥，其余配置项恢复默认；配置写操作前备份为 `config.yaml.bak`，校验不通过时不覆盖原文件。

## [2.5.3] - 2026-11-22

### 新增

- 仓库从 `Tools` 拆分为独立的 mihomo 脚本仓库，`tests/smoke.sh`、GitHub Actions CI、`.gitignore`、`.gitattributes`、PR / Issue 模板一并建立。

### 变更

- 默认配置与服务模板从 `Config/`、`Service/` 子目录提到仓库根目录（`mihomo.yaml`、`mihomo.service`、`mihomo.openrc`）。
- 脚本内仓库地址迁移到 `Abcd789JK/mihomo_scripts`。

### 修复

- `mihomo.service`、`mihomo.openrc` 原为 CRLF 行尾，systemd / OpenRC 会把 `\r` 读进路径导致启动失败，已统一为 LF。
