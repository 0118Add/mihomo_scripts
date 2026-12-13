# 更新日志

## [2.6.13] - 2026-12-13

### 修复

- 卸载保留配置时复制或设权限失败就中止，不再删原配置。
- 默认配置安装失败时停下并报错，不再打印“安装完成”，安装器保留可重试。
- 配置文件不存在时改面板密钥直接报错，不再造出空配置；每一步失败都中止。
- 面板密钥随机生成失败时中止，不再用可猜的兜底值；沿用旧密钥改用环境变量传递，含反斜杠的密钥不会被改写。
- 更新内核时按版本号判断方向，远端更旧时阻止降级；alpha 通道提示改为“版本不同”。
- 删除订阅写入失败时不再报成功。
- 识别不到 init 系统且 mihomo 进程仍在运行时中止卸载，提示手动停止。
- 菜单显示的面板密钥改用正确的读取函数，不再拼错；删除无人能进的面板菜单死代码。
- README 通道说明跟上覆盖安装默认沿用当前通道的行为；修正更新日志一行写错的文件名。

### 变更

- 两个脚本加运行锁：同时开两个窗口跑脚本，第二个会被拒绝；菜单重装调用子安装器时继承父进程的锁。无 `flock` 的精简系统退化为目录锁。
- sysctl 转发配置改写独占文件 `/etc/sysctl.d/99-mihomo-forward.conf`；卸载时删除它，旧的 `99-ip-forward.conf` 只删本脚本写入的两行，其他内容保留。

### 测试

- Bash 语法检查（`bash -n`）通过，ShellCheck 0 告警，`tests/smoke.sh` 全部通过（含新增第 11 节回归检查）。
- 沙箱内完整安装一次成功；卸载保留失败、配置不存在、锁冲突、旧密钥沿用、阻止降级、删订阅失败、sysctl 清理、init 未知中止卸载均逐条实测。

## [2.6.12] - 2026-12-12

### 修复

- 修改订阅时只替换订阅自身的 `url:`，多行 health-check 写法不再被误改；名称含双引号、链接含反斜杠的订阅也能正确修改（A1/A5）。
- Alpine 上订阅名不再带引号和方括号（A2）。
- `wait_active` 改为连续 3 次检测到运行中才判成功，避免启动瞬间误报（A3）。
- 地区分组改用完整词与英文缩写词边界匹配，并为各组加国旗，“其它地区”同步调整（A4）。
- `http_redirect` 的 wget 分支不再使用 `--max-redirect=0`，GNU/BusyBox wget 均可取到正确跳转地址（A6）。
- 段头带注释（`proxy-providers: # 注释`）可被识别；面板密钥读取兼容引号、空格与行尾注释（A7）。
- 校验配置时带 `-d /root/mihomo`，不再残留 `/root/.config/mihomo/cache.db`（A8）。
- apt 安装依赖前先执行 `apt-get update`（B1）。
- 正式版校验值只向 `api.github.com` 直连获取，不再经镜像；测试版校验文件从镜像获取时给出警告（B2）。
- 测速只统计实际传输数据的时间，不再计入建连等待（B3）。
- 查版本号与校验值不再“先探测再请求”，更新内核时不再重复查询版本号（B5）。
- 覆盖安装默认沿用当前内核通道（B6）。
- 主菜单输错后停下等待按键，警告不再一闪而过；修正 5 处提示语与文件末尾换行，卸载时“服务本就未运行”不再计为失败（B7/B8）。
- 预发布版本号改为按段比较，`beta.2` 正确小于 `beta.10`（B9）。

### 变更

- `mihomo.service`、`mihomo.openrc` 补文件末尾换行；`resolve_url` 注释补充说明缓存前缀不生效的原因（B4）。

### 测试

- Bash 语法检查（`bash -n`）通过，ShellCheck 0 告警，`tests/smoke.sh` 全部通过。
- 修改版 `install.sh` 在沙箱内完整安装一次成功。

## [2.6.11] - 2026-12-04

### 变更

- 2.6.0 之前的记录不再保留，只维护 2.6.0 起的条目。

### 测试

- Bash 语法检查通过。
- ShellCheck 检查通过。
- 冒烟测试通过。

## [2.6.10] - 2026-12-04

### 移除

- 移除菜单 11「查看日志」及其 OpenRC `logread` 探测：BusyBox `logread` 读的是 `syslogd -C` 创建的共享内存缓冲区，Alpine 默认配置未启用 `-C`，该入口在默认环境下长期不可用；systemd 侧的 `journalctl` 也可直接手动执行。
- 菜单编号保持不变：10 之后直接是 12，其余菜单项编号与功能不受影响。启动失败提示（`log_view_cmd`）与 `mihomo.openrc` 的 stdout / stderr 转发配置保留。

### 测试

- 冒烟测试第 9 组去掉菜单 11 的 `logread` 入口断言，第 10 组去掉 syslog 探测断言，其余关键路径回归断言保留。
- Bash 语法检查通过。
- ShellCheck 检查通过。
- 冒烟测试通过。

## [2.6.9] - 2026-12-03

### 修复

- 非交互（管道 / 无 TTY）安装不再卡在订阅环节中断：此前「是否添加机场订阅」在非交互环境默认按 `y` 处理，走到订阅输入时 `read` 遇 EOF 直接退出（退出码 130），留下「内核已装、开机自启已设、却没有 config.yaml」的半成品；现在非交互安装固定只装默认配置，订阅改用菜单 10 补充。
- 配置文件缺失时 `修改订阅` / `删除订阅` 不再输出 `awk: fatal` 并误报「当前没有任何订阅可供删除」：`count_providers` 对不存在的文件直接返回 `0`，两个入口先给出「配置文件不存在」再返回；这类失败也不会再在未兜底的调用点被 `set -e` 放大成中断。
- 安装进度序号修正：`STEP_TOTAL` 由 11 改为与实际一致的数量 10，不再出现最高只到 `[10/11]` 的进度。
- 启动失败提示在 OpenRC 下不再输出 systemd 命令：`apply_config` 与默认配置安装路径统一走 `log_view_cmd`，OpenRC 提示 `logread | grep -i mihomo`；失败后要求手动重启的提示改为「mihomo 菜单 6」，不再写死 `systemctl restart mihomo`。
- Issue 模板的日志获取说明改为 OpenRC 走 `logread | grep -i mihomo`，不再指向 2.6.8 起已不再写入的 `/var/log/mihomo.log`。

### 测试

- 冒烟测试新增第 10 组：`STEP_TOTAL` 与 `step` 调用次数一致性、非交互订阅默认值、配置缺失守卫、启动失败提示不再硬编码 `journalctl`、Issue 模板日志说明。
- Bash 语法检查通过。
- ShellCheck 检查通过。
- 冒烟测试通过。

## [2.6.8] - 2026-12-02

### 修复

- OpenRC（Alpine）下内核没有任何日志：`mihomo.openrc` 增加 `output_logger` / `error_logger`，把 stdout / stderr 转发给 `logger` 并统一打 `mihomo` 标签；此前 `supervise-daemon` 直接丢弃子进程输出。
- 菜单 11 在 OpenRC 下改为 `logread -f` 实时查看日志，不再提示「不支持」后直接返回；systemd 仍执行 `journalctl -u mihomo -o cat -f`。
- 启动失败提示按 init 系统区分：systemd 提示 `journalctl -u mihomo -n 50`，OpenRC 提示 `logread | grep -i mihomo`，不再固定输出 systemd 命令。

### 变更

- 状态界面标签「脚本更新」改为「脚本更新时间」，明确它取自 `/usr/bin/mihomo` 文件头的 `# date` 字段，与内核版本、当前系统时间无关。
- README 按仓库实况重写：补充 CI / Release / License 徽章与真实目录树，区分「运行前必须自备」与「安装器自动安装」的依赖，明确 Bash 与 OpenRC 的 syslog 前提；PVE / LXC 的操作步骤收敛到 `pve-tun.md`，面板与订阅说明按实际代码校正。

### 安全

- `.gitignore` 补充 `config*.yaml` / `config*.yml`，覆盖 `config-local.yaml` 这类本机分片配置；删除重复的 `!.env.example` 与指向不存在目录的 `!docs/examples/`，根模板与 `*.example.*` 例外保持不变。

### 测试

- 冒烟测试新增第 9 组：校验 `mihomo.openrc` 的 stdout / stderr 转发配置与 `mihomo.sh` 的 OpenRC 日志入口，防止服务文件再次丢失日志。
- Bash 语法检查通过。
- ShellCheck 检查通过。
- 冒烟测试通过。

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
