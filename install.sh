#!/usr/bin/env bash

# --------------------------------------------------
# name   : install.sh
# desc   : 一键安装 mihomo 内核、系统服务与管理面板并生成订阅配置
# date   : 2026-12-16 19:06:25
# author : ChatGPT JK789
# ver    : 2.6.22
# --------------------------------------------------

# 与 mihomo.sh 共用同名函数，改动需同步两份；
# main / usage / print_header 因入口职责不同各自实现，不参与同步。
# 脚本发布通道固定为 main：安装、更新与配套文件一律取自 main 分支。
# mihomo 内核通道（stable / alpha）与脚本发布通道相互独立，由 --channel 选择。

# 必须用 bash 运行：dash/sh 不支持 pipefail、[[ ]] 与进程替换。
# 该守卫必须早于 set -Eeuo pipefail，否则在 sh 下会先抛出晦涩的 set 报错，
# 因此刻意使用单括号 [ ]。
if [ -z "${BASH_VERSION:-}" ]; then
    printf '%s\n' '错误：请使用 bash 运行本脚本' >&2
    exit 1
fi

# 启用 Bash 严格模式。
set -Eeuo pipefail

# 检查并确认当前进程具备 Root 权限。
if (( EUID != 0 )); then
    printf '[ERROR] 此脚本必须以 root 权限运行。\n' >&2
    printf '请使用以下命令重新运行（已保留原有参数）：\n  sudo -- bash %q' "$0" >&2
    if (( $# > 0 )); then
        printf ' %q' "$@" >&2
    fi
    printf '\n' >&2
    exit 1
fi

# 声明当前脚本版本，必须与文件头 ver 完全一致。
readonly SCRIPT_VERSION="2.6.22"

# 收紧新建文件的默认权限：配置与临时文件只允许属主访问。
umask 077

# 脚本元数据：标题、版本、用途统一从这里取值，避免多处硬编码。
readonly SCRIPT_NAME="mihomo 一键安装脚本"
readonly SCRIPT_AUTHOR="ChatGPT JK789"
readonly SCRIPT_DESCRIPTION="安装并配置 mihomo 内核、系统服务与管理面板"

readonly ROOT_DIR="/root/mihomo"
readonly CONFIG_FILE="${ROOT_DIR}/config.yaml"
readonly BIN_FILE="${ROOT_DIR}/mihomo"
readonly VERSION_FILE="${ROOT_DIR}/version.txt"
readonly SHELL_FILE="/usr/bin/mihomo"
readonly SERVICE_SYSTEMD="/etc/systemd/system/mihomo.service"
readonly SERVICE_OPENRC="/etc/init.d/mihomo"
readonly SYSCTL_FILE="/etc/sysctl.d/99-mihomo-forward.conf"

# 仓库地址与脚本发布通道：脚本与配套文件固定取自 main 分支。
readonly REPO_URL="https://raw.githubusercontent.com/Abcd789JK/mihomo_scripts"
readonly SHELL_REPO="Abcd789JK/mihomo_scripts"
readonly REPO_RAW="${REPO_URL}/main"
readonly CONFIG_URL="${REPO_RAW}/config.yaml"
readonly SERVICE_URL_SYSTEMD="${REPO_RAW}/mihomo.service"
readonly SERVICE_URL_OPENRC="${REPO_RAW}/mihomo.openrc"
readonly SHELL_URL="${REPO_RAW}/mihomo.sh"
readonly MIHOMO_RELEASE="https://github.com/MetaCubeX/mihomo/releases/download"
readonly MIHOMO_VERSION_URL="${MIHOMO_RELEASE}/Prerelease-Alpha/version.txt"
readonly MIHOMO_API="https://api.github.com/repos/MetaCubeX/mihomo/releases/latest"
readonly MIHOMO_API_TAGS="https://api.github.com/repos/MetaCubeX/mihomo/releases/tags"
readonly WEBUI_URL="https://github.com/Zephyruso/zashboard/archive/refs/heads/gh-pages.zip"
# proxy-providers 段头正则的唯一定义：允许行尾注释。grep 直接用，awk 经 -v re_pp 传入，
# 改段头判定规则只改这一处，不要在各函数里再抄一份字面量。
readonly RE_PROXY_PROVIDERS='^proxy-providers:[[:space:]]*(#.*)?$'

readonly MIRRORS=("https://gh-proxy.com" "https://github.boki.moe")
# 探测顺序以 GitHub 自身可达性为准，Google 仅作通用连通性兜底。
readonly PROBE_TARGETS=(
    "https://github.com/robots.txt"
    "https://www.gstatic.com/generate_204"
    "https://www.cloudflare.com/cdn-cgi/trace"
)

distro="unknown"
pkg_mgr=""
init_sys=""
arch=""
arch_raw=""
version=""
channel=""             # 空=未指定（交互询问，默认 stable）；stable=正式版 / alpha=测试版（内核通道）
ipv4=""
use_cdn=false
url_prefix=""          # 空 = 直连；非空 = 已验证可用的镜像前缀
resolved_url=""        # resolve_url 的结果（全局返回，避免子 shell 丢失选源结论）
race_winner=-1         # race_probe 胜出候选下标
source_decided=0       # 1=本轮已测速/下载验证选源，后续下载不再重复探测
source_decided_at=-600 # 选源结论时刻（SECONDS），超过 10 分钟重新探测，避免网络变化后用旧结论
network_info_at=-60    # detect_network_info 上次执行时刻（SECONDS），10 秒内复用
controller_secret=""   # 面板密钥，安装时本地生成并写入配置
secret_enabled=1       # 是否启用面板密钥：1=启用 0=禁用（由 ask_secret 决定）
keep_existing=1        # 覆盖安装是否保留现有订阅与配置：1=保留并备份 0=不保留不备份（由 prepare_dirs 决定）
tmp_files=()
active_job_pids=()  # 竞速探测子进程登记：信号退出时 cleanup 据此清理，不留孤儿
lock_held_dir=""       # 本进程创建（或 exec 接管）的目录锁路径，cleanup 时删除；借用父进程锁时为空
self_installer=""      # 本次运行的安装脚本绝对路径，由 resolve_self_path 在 cd 之前填充

# 颜色常量由 setup_colors 按终端能力初始化，默认全部为空字符串，
# 以保证严格模式下取值安全，且非交互环境下不输出 ANSI 控制字符。
COLOR_RESET=''
COLOR_RED=''
COLOR_GREEN=''
COLOR_YELLOW=''
COLOR_BLUE=''
COLOR_CYAN=''
COLOR_GRAY=''

# 根据终端能力和 NO_COLOR 初始化颜色。
# stdout 与 stderr 都必须是交互终端才启用，避免任一输出流被重定向时把转义符写入文件；
# NO_COLOR 只要存在（包括空值）就禁用；TERM 为 dumb 或缺失时同样禁用。
setup_colors() {
    if [[ -t 1 && -t 2 && -z "${NO_COLOR+x}" && -n "${TERM:-}" && "$TERM" != 'dumb' ]]; then
        COLOR_RESET=$'\033[0m'
        COLOR_RED=$'\033[31m'
        COLOR_GREEN=$'\033[32m'
        COLOR_YELLOW=$'\033[33m'
        COLOR_BLUE=$'\033[34m'
        COLOR_CYAN=$'\033[36m'
        COLOR_GRAY=$'\033[90m'
    fi
}

# 安装过程不生成日志文件：所有信息与错误都直接输出到 stderr，
# 终端里的可见输出就是唯一诊断依据，避免日志与屏幕内容重复。
# 输出普通信息日志；日志统一写入 stderr，避免污染可供管道消费的 stdout。
log_info() {
    printf '%s[INFO]%s %s\n' "$COLOR_BLUE" "$COLOR_RESET" "$*" >&2
}

# 输出成功日志；只有操作确认完成并验证成功后才允许调用。
log_success() {
    printf '%s[ OK ]%s %s\n' "$COLOR_GREEN" "$COLOR_RESET" "$*" >&2
}

# 输出警告日志；用于非致命问题与风险提示。
log_warn() {
    printf '%s[WARN]%s %s\n' "$COLOR_YELLOW" "$COLOR_RESET" "$*" >&2
}

# 输出错误日志；用于操作失败与错误原因。
log_error() {
    printf '%s[ERROR]%s %s\n' "$COLOR_RED" "$COLOR_RESET" "$*" >&2
}

# 输出调试日志；仅在 MIHOMO_DEBUG=1 时启用，避免默认刷屏。
log_debug() {
    if [[ "${MIHOMO_DEBUG:-0}" == '1' ]]; then
        printf '%s[DEBUG]%s %s\n' "$COLOR_GRAY" "$COLOR_RESET" "$*" >&2
    fi
}

# 输出错误并立即终止脚本；仅脚本入口层允许调用。
# 副作用：向 stderr 输出错误并以状态码 1 退出。
die() {
    log_error "$*"
    exit 1
}

# 分隔线固定为 50 个可见 ASCII 字符，长度不含 ANSI 颜色控制字符。
readonly HR="--------------------------------------------------"
readonly HR_EQ="=================================================="

# 打印单线分隔线。
hr() {
    printf '%s\n' "${COLOR_BLUE}${HR}${COLOR_RESET}"
}

# 打印双线分隔线。
hreq() {
    printf '%s\n' "${COLOR_BLUE}${HR_EQ}${COLOR_RESET}"
}

# 打印"标签 值"行；顶格输出，标签统一青色，值由调用方按语义选择颜色。
kv() {
    local label="${1:?kv 缺少标签参数}"
    local value="${2-}"

    printf '%s%s%s %s\n' "$COLOR_CYAN" "$label" "$COLOR_RESET" "$value"
}

# 清理脚本运行期间登记的临时文件与临时目录，并释放本进程持有的目录锁。
# 只删除 tmp_files 中登记且由本脚本创建的对象，避免误删用户既有文件。
# 目录锁只删自己创建（或 exec 接管）的那把：借用父进程锁的子安装器 lock_held_dir
# 为空，不会误删父进程的锁；flock 随进程退出自动释放，无需处理。
cleanup() {
    local temp_path job_pid
    for job_pid in "${active_job_pids[@]}"; do
        [[ -n "$job_pid" ]] && stop_job_tree "$job_pid"
    done
    active_job_pids=()

    for temp_path in "${tmp_files[@]}"; do
        [[ -n "$temp_path" && -e "$temp_path" ]] || continue
        rm -rf -- "$temp_path"
    done
    if [[ -n "${lock_held_dir:-}" ]]; then
        rm -f -- "${lock_held_dir}/pid" 2>/dev/null || true
        rmdir -- "$lock_held_dir" 2>/dev/null || true
        lock_held_dir=""
    fi
    return 0
}

# 注册退出与中断清理；信号退出后仍由 EXIT Trap 统一回收本次创建的资源。
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
# 安装流程总步骤数，用于 step 输出进度序号；必须与 install_mihomo 中的 step 调用次数一致
# （tests/smoke.sh 会比对两处数量，改流程时同步改这里）。
readonly STEP_TOTAL=10
step_cur=0

# 打印带序号的步骤标题，序号自动递增。
step() {
    step_cur=$((step_cur + 1))
    printf '\n%s\n' "${COLOR_CYAN}[${step_cur}/${STEP_TOTAL}] $*${COLOR_RESET}"
}

# 打印子命令说明行；命令列固定 15 列宽并左对齐，命令绿色、说明默认色。
cmd_row() {
    printf '%s%-15s%s%s\n' "$COLOR_GREEN" "$1" "$COLOR_RESET" "$2"
}

# 打印脚本启动标题，与 Backup_Win 等非管理脚本保持同一标题格式：
# 双线 → 名称/作者（标签青色、顶格）→ 单线 → 说明（标签青色）→ 双线。
# 标题只包含名称、版本与用途，不显示任何文件系统路径。
print_script_header() {
    hreq
    printf '%s名  称%s %s v%s\n' "$COLOR_CYAN" "$COLOR_RESET" "$SCRIPT_NAME" "$SCRIPT_VERSION"
    printf '%s作  者%s %s\n' "$COLOR_CYAN" "$COLOR_RESET" "$SCRIPT_AUTHOR"
    hr
    printf '%s说  明%s %s\n' "$COLOR_CYAN" "$COLOR_RESET" "$SCRIPT_DESCRIPTION"
    hreq
}

# 防止两个窗口同时操作互相覆盖：整个脚本只允许一个实例在改系统。
# 锁放在 root 独占目录 /run/mihomo-scripts（700）：/run/lock 所有人可写，
# 低权限进程可预埋符号链接，让 root 打开锁文件时截断目标文件，故不用。
# flock 可用时用描述符 9 持锁；不可用时（精简系统）退化为 mkdir 原子锁，
# 锁目录内写 pid 文件标明持有者；锁在 /run 下，重启自动清。
# 继承判断不只看环境变量：flock 模式验证描述符 9 确实指向锁文件，目录锁
# 模式验证 pid 文件。菜单重装的子安装器借用父进程的锁（不负责删除），
# 自更新/重装 exec 换进程后同 pid 接管并负责删除；预先导出 MH_LOCK_HELD=1
# 而没有真实锁的，一律按未持锁处理。
acquire_lock() {
    local lock_home="/run/mihomo-scripts"
    local lock_file="${lock_home}/lock" lock_dir="${lock_home}/lock.d"
    local owner_pid=""

    if [[ "${MH_LOCK_HELD:-}" == "1" ]]; then
        # flock 继承：描述符 9 必须真实存在且指向锁文件
        if [[ -e /proc/$$/fd/9 ]] \
            && [[ "$(readlink /proc/$$/fd/9 2>/dev/null)" == "$lock_file" ]]; then
            return 0
        fi
        # 目录锁继承：pid 与本进程相同是 exec 接管（负责删除），
        # 与父进程相同是子安装器借用（不删除）；其余情况不认。
        if [[ "${MH_LOCK_DIR_HELD:-}" == "$lock_dir" && -d "$lock_dir" && ! -L "$lock_dir" ]]; then
            owner_pid=$(cat "${lock_dir}/pid" 2>/dev/null || true)
            if [[ "$owner_pid" == "$$" ]]; then
                lock_held_dir="$lock_dir"
                return 0
            fi
            if [[ -n "$owner_pid" && "$owner_pid" == "$PPID" ]]; then
                return 0
            fi
        fi
        # 环境变量声称持锁却验不过：按未持锁继续抢，抢不到自然会报错
    fi

    # 锁目录必须 root 独占：已存在但属主不对或是符号链接时拒绝使用
    if [[ -L "$lock_home" ]] \
        || { [[ -e "$lock_home" ]] && [[ ! -d "$lock_home" || ! -O "$lock_home" ]]; }; then
        die "锁目录 ${lock_home} 异常（符号链接或属主非 root），请检查后重试"
    fi
    if ! mkdir -p "$lock_home" 2>/dev/null || ! chmod 700 "$lock_home" 2>/dev/null; then
        die "无法创建锁目录 ${lock_home}，请检查 /run 是否可写"
    fi

    if command -v flock >/dev/null 2>&1; then
        if [[ -L "$lock_file" ]] \
            || { [[ -e "$lock_file" ]] && [[ ! -f "$lock_file" || ! -O "$lock_file" ]]; }; then
            die "锁文件 ${lock_file} 异常（符号链接或属主非 root），请检查后重试"
        fi
        # 先在子 shell 里试开：exec 重定向失败会让非交互 shell 直接退出，|| 救不回来。
        # 用 >> 追加打开，不截断文件内容。
        if (exec 9>>"$lock_file") 2>/dev/null; then
            exec 9>>"$lock_file"
            if ! flock -n 9; then
                die "另一个窗口正在运行 mihomo 脚本，请等它结束后再操作"
            fi
            export MH_LOCK_HELD=1
            return 0
        fi
        # 试开失败（如文件系统只读）退化为目录锁，再失败由下面统一报错
    fi

    if ! mkdir "$lock_dir" 2>/dev/null; then
        # 存活检查：持有者 pid 已不存在说明是异常退出残留，清掉重试一次；
        # pid 还活着（或读不到）一律按占用处理，不抢锁。
        owner_pid=$(cat "${lock_dir}/pid" 2>/dev/null || true)
        if [[ "$owner_pid" =~ ^[0-9]+$ ]] && ! kill -0 "$owner_pid" 2>/dev/null \
            && mv -- "$lock_dir" "${lock_dir}.stale.$$" 2>/dev/null; then
            rm -rf -- "${lock_dir}.stale.$$"
            mkdir "$lock_dir" 2>/dev/null || die "另一个窗口正在运行 mihomo 脚本，请等它结束后再操作"
        else
            die "另一个窗口正在运行 mihomo 脚本（或上次异常退出留下了锁目录 ${lock_dir}，确认没有脚本在跑后可手动删除）"
        fi
    fi
    printf '%s\n' "$$" >"${lock_dir}/pid" 2>/dev/null || true
    lock_held_dir="$lock_dir"
    export MH_LOCK_HELD=1
    export MH_LOCK_DIR_HELD="$lock_dir"
}

# 检查指定命令是否可用。
command_exists() { command -v "$1" >/dev/null 2>&1; }

# 是否处于交互终端：curl | bash 等管道场景下为假，
# 各交互点据此取默认值，避免 read 遇 EOF 直接退出。
is_interactive() { [[ -t 0 ]]; }

# 把 $0 绝对化并缓存到 self_installer。
# 必须在任何 cd 之前调用：prepare_dirs 会 cd 到 ROOT_DIR，之后相对路径 $0 就失效了。
resolve_self_path() {
    local p="${0:-}" dir
    [[ -n "$p" && "$p" != -* ]] || return 0
    dir=$(cd -- "$(dirname -- "$p")" 2>/dev/null && pwd -P) || return 0
    [[ -n "$dir" ]] || return 0
    self_installer="${dir}/$(basename -- "$p")"
}

# 安装成功后删除本次运行的安装脚本。
# 任一守卫不满足就跳过——宁可保留也不误删（尤其不能删掉仓库源码或调用者的脚本）
remove_installer() {
    local self="$self_installer" name
    [[ -n "$self" ]] || return 0

    # 必须是普通文件：排除 /dev/fd/63（bash <(...)）、目录、软链
    [[ -f "$self" && ! -L "$self" ]] || return 0

    # 排除被 source / bash -c 调用时 $0 指向 shell 本身的情况
    name=$(basename -- "$self")
    case "$name" in
        bash|sh|dash|-bash) return 0 ;;
    esac

    # 内容指纹自证：确认这个文件确实是本安装脚本
    grep -q 'mihomo 一键安装脚本' "$self" 2>/dev/null || return 0
    grep -q '^readonly SCRIPT_VERSION=' "$self" 2>/dev/null || return 0

    # 源码目录保护：同目录存在 mihomo.sh 说明是仓库检出，删了会丢源文件
    if [[ -f "$(dirname -- "$self")/mihomo.sh" ]]; then
        log_info "检测到源码目录，保留 ${name}"
        return 0
    fi

    # 删除失败不影响安装结果：只提示，不 die、不污染退出码
    if rm -f -- "$self" 2>/dev/null; then
        log_info "已删除安装脚本：${self}"
    else
        log_warn "安装脚本未能自动删除（权限或只读文件系统），可手动执行：rm -f ${self}"
    fi
    return 0
}

# 原子替换文件：先在同一目录生成唯一临时文件写入内容，再 mv 覆盖目标。
# 参数：$1 表示源文件，$2 表示目标文件，$3 表示目标权限（默认 644）。
# 返回：成功返回 0，任一步失败返回 1；失败时不会留下临时文件。
# 副作用：覆盖目标文件，调用方必须自行完成备份与内容校验。
atomic_install() {
    local source_file="$1"
    local target_file="$2"
    local target_mode="${3:-644}"
    local stage_file

    # mktemp 保证临时文件与目标同目录（同一文件系统），mv 才是原子替换。
    if ! stage_file="$(mktemp "$(dirname "$target_file")/.$(basename "$target_file").XXXXXX" 2>/dev/null)"; then
        return 1
    fi
    if ! cp -f -- "$source_file" "$stage_file" 2>/dev/null; then
        rm -f -- "$stage_file"
        return 1
    fi
    if ! chmod "$target_mode" "$stage_file" 2>/dev/null; then
        rm -f -- "$stage_file"
        return 1
    fi
    if ! mv -f -- "$stage_file" "$target_file" 2>/dev/null; then
        rm -f -- "$stage_file"
        return 1
    fi
    return 0
}

# 安全读取：EOF(Ctrl+D) 时优雅退出，避免被 set -e 静默中断。
read_input() { # $1=变量名 $2=提示语
    local target_var="$1" prompt_text="$2" input_value=""
    if ! IFS= read -rp "$prompt_text" input_value; then
        printf '\n'
        log_error "输入已中断，退出"
        exit 130
    fi
    printf -v "$target_var" '%s' "$input_value"
}

# 交互确认：回车取默认值；只有精确的 y/yes（大小写不敏感）为是，
# yeah、yolo 这类以 y 开头的输入一律为否，避免误触危险操作。
confirm() { # $1=提示语 $2=默认值
    local prompt="$1" default_answer="${2:-n}" answer=""
    read_input answer "${COLOR_CYAN}${prompt}${COLOR_RESET} "
    answer=${answer:-$default_answer}
    answer=${answer//[[:space:]]/}
    case "${answer,,}" in
        y|yes) return 0 ;;
        *)     return 1 ;;
    esac
}

# YAML 双引号值转义（单行字段用：换行/制表压成空格，适合订阅链接与名称）。
sanitize_yaml() {
    local v="$1"
    v=${v//$'\r'/}
    v=${v//$'\n'/ }
    v=${v//$'\t'/ }
    v=${v//\\/\\\\}
    v=${v//\"/\\\"}
    printf '%s' "$v"
}

# YAML 双引号值完整转义（面板密钥用：控制字符写成转义序列，读回时原样还原，
# 不能像 sanitize_yaml 那样压成空格，否则沿用旧密钥会悄悄改变密钥本身）。
escape_yaml_dq() {
    local v="$1"
    v=${v//\\/\\\\}
    v=${v//\"/\\\"}
    v=${v//$'\n'/\\n}
    v=${v//$'\r'/\\r}
    v=${v//$'\t'/\\t}
    v=${v//$'\b'/\\b}
    v=${v//$'\f'/\\f}
    v=${v//$'\v'/\\v}
    v=${v//$'\a'/\\a}
    v=${v//$'\e'/\\e}
    printf '%s' "$v"
}

# 发行版识别：先按 ID 匹配，再按 ID_LIKE 回退，覆盖各发行版衍生版本。
# 未识别的发行版不再直接退出，而是降级为"不自动装依赖"，工具齐全时仍可安装。
detect_distro() {
    [[ -r /etc/os-release ]] || die "无法识别系统类型：缺少 /etc/os-release"
    # shellcheck disable=SC1091
    . /etc/os-release

    distro="${ID:-unknown}"
    # 界面统一用规范品牌名；包管理器判断仍基于原始 ID_LIKE，不受影响。
    case "$distro" in
        debian)              distro="Debian" ;;
        ubuntu)              distro="Ubuntu" ;;
        alpine)              distro="Alpine" ;;
        arch)                distro="Arch" ;;
        centos)              distro="CentOS" ;;
        rhel|redhat)         distro="RHEL" ;;
        fedora)              distro="Fedora" ;;
        opensuse*|suse|sles) distro="openSUSE" ;;
        unknown)             distro="Unknown" ;;
        *)                   distro="${distro^}" ;;
    esac
    pkg_mgr=""
    local candidate
    # ID_LIKE 可能含多个值（如 "rhel centos fedora"），逐个尝试
    for candidate in ${ID:-} ${ID_LIKE:-}; do
        case "$candidate" in
            debian|ubuntu)
                pkg_mgr="apt" ;;
            fedora)
                pkg_mgr="dnf" ;;
            arch)
                pkg_mgr="pacman" ;;
            alpine)
                pkg_mgr="apk" ;;
            opensuse*|suse|sles)
                pkg_mgr="zypper" ;;
            *)
                continue ;;
        esac
        break
    done

    if [[ -z "$pkg_mgr" ]]; then
        pkg_mgr="none"
        log_warn "未识别的发行版：${distro}，将跳过依赖自动安装"
        log_warn "请自行确认已安装：curl 或 wget、unzip、gzip、jq、iproute2"
    fi

    detect_init
}

# init 系统识别：systemd 优先，其次 OpenRC；都识别不到时降级处理。
detect_init() {
    if [[ -d /run/systemd/system ]] \
        || { command_exists systemctl && [[ -d /etc/systemd/system ]]; }; then
        init_sys="systemd"
    elif command_exists rc-service && command_exists rc-update; then
        init_sys="openrc"
    else
        init_sys="unknown"
        log_warn "无法识别 init 系统，服务将不会自动配置"
    fi
}

# 按包管理器完整定义安装参数，避免尾部拼接 -qq
pkg_install() {
    case "$pkg_mgr" in
        apt)
            DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends "$@" ;;
        dnf)
            if command_exists dnf; then
                dnf install -y -q "$@"
            else
                yum install -y -q "$@"
            fi
            ;;
        pacman) pacman -S --noconfirm --needed "$@" ;;
        apk)    apk add --no-cache "$@" ;;
        zypper) zypper --non-interactive install "$@" ;;
        *) return 1 ;;
    esac
}

# ip 命令所属包名：Fedora/RHEL 系为 iproute，其余为 iproute2
pkg_iproute_name() {
    case "$pkg_mgr" in
        dnf) printf 'iproute' ;;
        *)   printf 'iproute2' ;;
    esac
}

# 探测资产是否存在：先 HEAD 取状态码，不把 20MB+ 的响应体拉下来。
# 不用 --range 打头，是因为部分镜像/CDN 忽略 Range 而直接返回整包，
# 20MB+ 的响应会在 --max-time 内超时，反而把存在的资产误判为不存在。
probe_asset() {
    local url="$1"
    http_head "$url" 6 && return 0
    # 部分镜像不支持 HEAD，退回范围请求兜底
    [[ "$(http_range_size "$url" 1 8)" != "0" ]]
}

# 内核资产存在性：直连与全部镜像并行竞速探测，任一可达即存在。
# 只探直连+镜像1 时，镜像2 可用也会误报未找到安装包。
asset_exists() { # $1=url
    local -a cands=("$1")
    local m
    for m in "${MIRRORS[@]}"; do
        cands+=("${m}/$1")
    done
    race_probe probe_asset "${cands[@]}"
}

# 下载器守卫：curl 与 wget 至少要有其一，否则后续下载全部无法进行。
# 用户能把脚本取回来就说明有其中一个，缺哪个按包管理器提示。
require_downloader() {
    if command_exists curl || command_exists wget; then
        return 0
    fi
    local hint=""
    case "${pkg_mgr:-}" in
        apt)    hint="apt-get install -y curl（或 wget）" ;;
        dnf)    hint="dnf install -y curl（或 wget）" ;;
        pacman) hint="pacman -S curl（或 wget）" ;;
        apk)    hint="apk add curl（或 wget）" ;;
        zypper) hint="zypper install -y curl（或 wget）" ;;
    esac
    if [[ -n "$hint" ]]; then
        die "未检测到 curl / wget，本脚本的下载功能依赖其中之一，请先执行：${hint}"
    fi
    die "未检测到 curl / wget，本脚本的下载功能依赖其中之一，请先安装后重试"
}

# 命令所属包名：flock 在 util-linux（Alpine 为 util-linux-misc），
# pgrep 在 procps 系，其余与命令同名。
pkg_name_for() { # $1=命令
    case "$1" in
        flock)
            [[ "$pkg_mgr" == "apk" ]] && printf 'util-linux-misc' || printf 'util-linux'
            ;;
        pgrep)
            case "$pkg_mgr" in
                dnf|pacman) printf 'procps-ng' ;;
                *)          printf 'procps' ;;
            esac
            ;;
        *) printf '%s' "$1" ;;
    esac
}

# 安装运行依赖：只装缺失的，不整组重装（curl/wget 由 require_downloader
# 保证有其一，都不自动安装；也不含 yq/git/nano）。
# 必需工具（unzip/gzip/jq）装不上就在改系统（sysctl/服务/配置）前中止；
# flock 缺失有目录锁退化、pgrep 缺失有 /proc 兜底，只警告不中止。
# Arch 不做部分升级：有缺失就中止并提示先完整升级，不自动 pacman -Syu。
install_dependencies() {
    local -a want_pkgs=() miss=()
    local t tz_pkg=""

    for t in unzip gzip jq flock pgrep; do
        command_exists "$t" || want_pkgs+=("$(pkg_name_for "$t")")
    done
    # 证书包不是命令：以证书文件是否存在为准
    [[ -f /etc/ssl/certs/ca-certificates.crt ]] || want_pkgs+=("ca-certificates")
    # 时区数据：openSUSE 包名为 timezone，缺失仅影响日志时间显示
    if [[ ! -d /usr/share/zoneinfo ]]; then
        [[ "$pkg_mgr" == "zypper" ]] && tz_pkg="timezone" || tz_pkg="tzdata"
        want_pkgs+=("$tz_pkg")
    fi
    # ip 命令以功能探测为准：Alpine 自带的 busybox ip 不支持 -o 输出
    if ! ip -o -4 addr show scope global >/dev/null 2>&1; then
        want_pkgs+=("$(pkg_iproute_name)")
    fi

    if (( ${#want_pkgs[@]} == 0 )); then
        log_success "运行依赖已就绪"
        return 0
    fi

    if [[ "$pkg_mgr" == "none" ]]; then
        log_warn "跳过依赖安装（未识别的包管理器），缺失：${want_pkgs[*]}"
    elif [[ "$pkg_mgr" == "pacman" ]]; then
        # Arch 部分升级不受官方支持：不先完整升级就 pacman -S 可能弄坏系统。
        # 不替用户自动 -Syu（耗时且可能要处理冲突），中止并给出明确指令。
        log_error "缺少依赖：${want_pkgs[*]}"
        die "Arch 请先完整升级再装依赖：pacman -Syu ${want_pkgs[*]}，然后重新运行安装脚本"
    else
        # 全新系统或刚建的容器软件包列表可能是空的，先更新一次，否则 unzip、jq 会装不上
        if [[ "$pkg_mgr" == "apt" ]]; then
            log_info "正在更新软件包列表..."
            apt-get update -qq >/dev/null 2>&1 || log_warn "软件包列表更新失败，依赖可能装不上"
        fi
        log_info "正在安装缺失依赖：${want_pkgs[*]}"
        pkg_install "${want_pkgs[@]}" || log_warn "部分依赖安装失败，下面逐项校验"
    fi

    for t in unzip gzip jq; do
        command_exists "$t" || miss+=("$t")
    done
    if (( ${#miss[@]} )); then
        die "缺少必要工具：${miss[*]}，请手动安装后重试（尚未改动系统配置）"
    fi
    command_exists flock || log_warn "未检测到 flock，运行锁将退化为目录锁（功能不受影响）"
    command_exists pgrep || log_warn "未检测到 pgrep，进程检查将使用 /proc 兜底"
    log_success "运行依赖已就绪"
}

# 有 curl 用 curl，没有则退回 wget：两种工具的参数差异在本层屏蔽，
# 上层只描述"要什么"，不关心"用什么"。
# curl / wget 都不自动安装——用户能把脚本取回来，说明至少有一个；
# 两个都没有时由 require_downloader 提前中止并给出安装命令。
# 有 curl 时走 curl 分支，保留原有的重试与超时策略。

# 取回内容写到标准输出：$1=URL $2=连接超时 $3=总超时。
http_get() {
    if command_exists curl; then
        curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout "$2" --max-time "$3" "$1" 2>/dev/null
    else
        wget -qO- --timeout="$3" -t 1 "$1" 2>/dev/null
    fi
}

# 下载到文件：$1=URL $2=输出文件 $3=总超时 $4=大小上限（字节，0=不限）。
# 低速中止防卡死源占满总超时（1KB/s 持续 60 秒才中止，不误杀正常慢速）；
# wget 的 --timeout 是单次读写超时，涓流卡死同样会被中止。关 fd9 不继承运行锁。
http_download() {
    if command_exists curl; then
        local -a size_opt=()
        [[ "${4:-0}" != "0" ]] && size_opt=(--max-filesize "$4")
        curl -fL --proto '=https' --proto-redir '=https' --retry 2 --retry-delay 2 --connect-timeout 10 --max-time "$3" \
            --speed-limit 1024 --speed-time 60 "${size_opt[@]}" -sS -o "$2" "$1" 9>&-
    else
        wget -q --tries=2 --timeout=30 -O "$2" "$1" 9>&-
    fi
}

# 探测可达性：完整请求但丢弃响应体。
# 不用 HEAD，是因为部分服务器不支持 HEAD 会直接返回错误，反而误判为不可达。
http_probe() { # $1=URL $2=总超时
    if command_exists curl; then
        curl -fsS --proto '=https' --proto-redir '=https' -o /dev/null --connect-timeout 3 --max-time "$2" "$1" 2>/dev/null
    else
        wget -q -O /dev/null --timeout="$2" -t 1 "$1" 2>/dev/null
    fi
}

# HEAD 探测：只取状态码、不取响应体，用于大资产的存在性判断。
http_head() { # $1=URL $2=总超时
    if command_exists curl; then
        local code
        code=$(curl -sSL --proto '=https' --proto-redir '=https' -I -o /dev/null -w '%{http_code}' \
                   --connect-timeout 5 --max-time "$2" "$1" 2>/dev/null || true)
        [[ "$code" == "200" || "$code" == "206" ]]
    else
        wget -q --spider --timeout="$2" -t 1 "$1" 2>/dev/null
    fi
}

# 取前 N 字节并报告实际大小：用于测速，以及大资产存在性的兜底判断。
http_range_size() { # $1=URL $2=字节数 $3=总超时
    local tmp n last
    last=$(( $2 - 1 ))
    tmp=$(mktemp 2>/dev/null) || { printf '0'; return 0; }
    if command_exists curl; then
        curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 4 --max-time "$3" --range "0-${last}" \
            -o "$tmp" "$1" 2>/dev/null || true
    else
        wget -q --timeout="$3" -t 1 --header="Range: bytes=0-${last}" \
            -O "$tmp" "$1" 2>/dev/null || true
    fi
    n=$(wc -c <"$tmp" 2>/dev/null) || n=0
    rm -f -- "$tmp"
    printf '%s' "${n// /}"
}

# 读取重定向目标地址：正式版版本号的兜底获取方式。
# wget 的响应头行首有两个空格，且重定时会附 " [following]" 后缀，都要剥掉。
http_redirect() { # $1=URL $2=总超时
    if command_exists curl; then
        curl -sSI --proto '=https' --proto-redir '=https' -o /dev/null -w '%{redirect_url}' \
            --connect-timeout 8 --max-time "$2" "$1" 2>/dev/null || true
    else
        local loc
        # 不用 --max-redirect=0：BusyBox wget 不认这个选项。
        # 让 wget 跟随跳转并打印每一跳的响应头，只取第一条 Location。
        loc=$(wget --server-response --spider --timeout="$2" -t 1 "$1" 2>&1 \
                | sed -n 's/^[[:space:]]*[Ll]ocation: *//p' | head -n 1 | tr -d '\r' || true)
        printf '%s' "${loc%%[[:space:]]*}"
    fi
}

# 探测地址是否可达（小文件用）
probe_url() {
    http_probe "$1" 8
}

# 终止后台探测及其子进程（curl/wget）：只 kill 子 shell 会留下孤儿进程继续占带宽，
# 且可能继承运行锁描述符。按 /proc 父子关系自底向上终止。
stop_job_tree() { # $1=pid
    local pid="$1" stat content rest child p i
    local -a tree=("$pid") frontier=("$pid") next=() fields=()
    # 先收集整棵进程树（自顶向下逐层找子进程），再统一终止
    while (( ${#frontier[@]} > 0 )); do
        next=()
        for stat in /proc/[0-9]*/stat; do
            [[ -r "$stat" ]] || continue
            content=$(<"$stat") || continue
            rest="${content##*) }"
            read -ra fields <<<"$rest" || continue
            for p in "${frontier[@]}"; do
                if [[ "${fields[1]:-}" == "$p" ]]; then
                    child="${stat#/proc/}"
                    next+=("${child%%/*}")
                    break
                fi
            done
        done
        tree+=("${next[@]}")
        frontier=("${next[@]}")
    done
    for p in "${tree[@]}"; do
        kill "$p" 2>/dev/null || true
    done
    # 限时等待：忽略 TERM 的进程不能让调用方无界 wait，超时 KILL 兜底
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        local alive=0
        for p in "${tree[@]}"; do
            kill -0 "$p" 2>/dev/null && alive=1
        done
        (( alive )) || return 0
        sleep 0.1 2>/dev/null || sleep 1
    done
    for p in "${tree[@]}"; do
        kill -9 "$p" 2>/dev/null || true
    done
}

# 并行竞速探测：全部候选同时探测，第一个成功者胜出并终止其余探测。
# 串行探测在直连被墙时要逐个等满超时（check_network 最坏 3×8 秒、resolve_url
# 最坏 3 个候选逐个超时），竞速后只等最快成功者，失败候选的超时不再叠加。
# 成功时 race_winner 为胜出候选下标；全部失败返回 1。
race_probe() { # $1=探测函数 其余=候选 URL
    local probe="$1"
    shift
    local -a urls=("$@") pids=() done_flags=()
    local i j pid alive rc
    race_winner=-1
    (( ${#urls[@]} > 0 )) || return 1
    for i in "${!urls[@]}"; do
        # 关闭锁描述符 9：探测进程不得继承运行锁
        ( "$probe" "${urls[$i]}" ) </dev/null >/dev/null 2>&1 9>&- &
        pids+=("$!")
        done_flags+=(0)
    done
    active_job_pids=("${pids[@]}")
    while true; do
        alive=0
        for i in "${!pids[@]}"; do
            (( done_flags[i] )) && continue
            pid="${pids[$i]}"
            if kill -0 "$pid" 2>/dev/null; then
                alive=1
                continue
            fi
            done_flags[i]=1
            rc=0
            wait "$pid" || rc=$?
            if (( rc == 0 )); then
                race_winner="$i"
                for j in "${!pids[@]}"; do
                    (( done_flags[j] )) && continue
                    stop_job_tree "${pids[$j]}"
                    wait "${pids[$j]}" 2>/dev/null || true
                done
                active_job_pids=()
                return 0
            fi
        done
        if (( ! alive )); then
            active_job_pids=()
            return 1
        fi
        sleep 0.05 2>/dev/null || sleep 1
    done
}

# 探测直连是否可用，据此决定优先走直连还是镜像。三个目标并行竞速，
# 任一可达即判定直连可用，不再逐个等满 8 秒超时。
check_network() {
    # 重新探测即旧选源结论失效：不清的话 resolve_url 10 分钟内仍走旧源，
    # 与本次探测结果脱节（日志说优先直连、实际仍走旧镜像）。
    source_decided=0
    url_prefix=""
    if race_probe probe_url "${PROBE_TARGETS[@]}"; then
        use_cdn=false
        log_info "网络环境正常，优先直连"
        return 0
    fi
    use_cdn=true
    log_warn "直连探测失败，优先尝试镜像加速"
}

# 地址解析：直连与镜像并行竞速探测，最快可达者胜出，结果写入全局 resolved_url。
# 不再用 resolved=$(resolve_url ...) 的子 shell 形式：那样 url_prefix 的选源结论
# 带不回调用方，每个文件都要重新探测一遍。
# $2=探测函数，默认 probe_url。probe_url 是全量 GET 且只等 8 秒，
# 仅适用于小文件；大资产（内核二进制、面板压缩包）必须传 probe_asset，
# 用 HEAD + Range 探测，否则慢速网络下会把可达地址误判为不可达。
resolve_url() { # $1=url $2=探测函数 $3=排除的源前缀（重试时传刚失败的源），结果写入全局 resolved_url
    local url="$1" probe="${2:-probe_url}" exclude="${3:-}" m
    local -a cands=() prefixes=() ordered=()
    resolved_url=""
    # 本轮已测速选源或已成功下载验证过：直接复用结论，不再逐文件重复探测。
    # 若该源实际下载失败，download_file 会依次换备用源并更新结论；
    # 排除的源正是复用结论时不复用，重新竞速且不把坏源放回候选。
    if (( source_decided && SECONDS - source_decided_at < 600 )) \
        && [[ -z "$exclude" || "$url_prefix" != "$exclude" ]]; then
        if [[ -n "$url_prefix" ]]; then
            resolved_url="${url_prefix}/${url}"
        else
            resolved_url="$url"
        fi
        return 0
    fi
    if [[ "$use_cdn" == true ]]; then
        ordered=("${MIRRORS[@]}" "")
    else
        ordered=("" "${MIRRORS[@]}")
    fi
    for m in "${ordered[@]}"; do
        [[ -n "$exclude" && "$m" == "$exclude" ]] && continue
        if [[ -n "$m" ]]; then
            cands+=("${m}/${url}")
        else
            cands+=("$url")
        fi
        prefixes+=("$m")
    done
    (( ${#cands[@]} > 0 )) || return 1
    race_probe "$probe" "${cands[@]}" || return 1
    url_prefix="${prefixes[$race_winner]}"
    if [[ -n "$url_prefix" ]]; then
        use_cdn=true
    else
        use_cdn=false
    fi
    resolved_url="${cands[$race_winner]}"
}

# 实测下载速度（KB/s），返回 0 表示不可用。
# curl 分支用 --range 限取 1MB，按纯传输耗时（不含建连与跳转）计算；wget 不汇报耗时，
# 改用 1 秒限时代理：取到的字节数即约等于 KB/s。
measure_speed() { # $1=url
    local url="$1" res got
    if command_exists curl; then
        res=$(curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 4 --max-time 4 --range 0-1048575 \
                  -o /dev/null -w '%{size_download} %{time_total} %{time_starttransfer}' "$url" 2>/dev/null || true)
        [[ -n "$res" ]] || { printf '0'; return 0; }
        # 只算真正传数据的时间（总耗时 - 首字节时间）：建连、TLS 握手和跳转是固定开销，
        # 样本只有 1MB 时算进去会让速度明显偏低。
        awk -v r="$res" 'BEGIN {
            n = split(r, a, " ")
            if (n < 3 || a[1] + 0 < 65536) { print 0; exit }
            t = a[2] - a[3]
            if (t < 0.02) t = 0.02
            printf "%d", a[1] / 1024 / t
        }'
        return 0
    fi
    got=$(http_range_size "$url" 1048576 1)
    [[ "$got" =~ ^[0-9]+$ ]] || got=0
    # 字节明显不足多半是错误页，不算速度
    (( got < 65536 )) && { printf '0'; return 0; }
    printf '%d' "$(( got / 1024 ))"
}

# 按实测速度选源：直连够快就走直连，否则与镜像比速度取最快。
# 解决"GitHub 直连可用但很慢"的场景 —— 仅判断可达性会误选慢速直连。
pick_fastest_source() { # $1=样本 URL（建议传真实待下载文件）
    local sample="$1" d s m best="" best_speed=0

    log_info "正在测速以选择下载源..."
    d=$(measure_speed "$sample")

    if (( d >= 512 )); then
        use_cdn=false
        url_prefix=""
        source_decided=1
        source_decided_at="$SECONDS"
        log_info "直连速度 ${d} KB/s，使用直连"
        return 0
    fi

    # 直连不够快时镜像逐个同条件测速：并行测会分摊带宽，
    # 与单独测的直连比不公平（镜像速度被系统性低估）。
    best_speed="$d"
    for m in "${MIRRORS[@]}"; do
        s=$(measure_speed "${m}/${sample}")
        if (( s > best_speed )); then
            best_speed="$s"
            best="$m"
        fi
    done

    if (( best_speed == 0 )); then
        log_error "直连与镜像均不可用，请检查网络"
        return 1
    fi

    source_decided=1
    source_decided_at="$SECONDS"
    if [[ -n "$best" ]]; then
        url_prefix="$best"
        use_cdn=true
        log_warn "直连 ${d} KB/s，${best} ${best_speed} KB/s，已切换镜像"
    else
        url_prefix=""
        use_cdn=false
        log_warn "直连 ${d} KB/s（较慢），镜像未测得更快，仍使用直连"
    fi
}

# 单次下载尝试，成功且非空才算通过。
fetch_to() { # $1=url $2=输出文件 $3=大小上限（字节）
    local url="$1" out="$2" max="${3:-5242880}" timeout=120
    # 超时分档：小文件（脚本/配置/服务）120 秒足够；大资产（内核/面板）放宽，
    # 卡死源由 http_download 的低速中止兜底，不占满总超时。
    (( max > 5242880 )) && timeout=900
    http_download "$url" "$out" "$timeout" "$max" || return 1
    [[ -s "$out" ]]
}

# 下载内容校验：非空、不超上限、不是 HTML 错误页（本项目下载物无 HTML）。
# 只看传输层成功会把镜像 200 错误页当成功，坏源结论还被复用。
valid_download() { # $1=文件 $2=大小上限（字节）
    local file="$1" max="${2:-5242880}" size head_lc
    [[ -s "$file" ]] || return 1
    size=$(wc -c <"$file" 2>/dev/null | tr -d ' ')
    [[ "$size" =~ ^[0-9]+$ ]] && (( size <= max )) || return 1
    head_lc=$(head -c 512 "$file" 2>/dev/null | tr -d '\000' | tr '[:upper:]' '[:lower:]')
    head_lc="${head_lc#"${head_lc%%[![:space:]]*}"}"
    case "$head_lc" in
        '<!doctype html'*|'<html'*|'<head'*) return 1 ;;
    esac
    return 0
}

# 统一下载：不可预测 .part 临时文件 + 内容校验通过才 mv，失败依次换源。
# $4=探测函数，大资产（二进制、面板包）必须传 probe_asset，避免全量 GET 探测拖慢或误判；
# $5=大小上限（字节），缺省按探测函数分档：大资产 200MB，其余 5MB。
download_file() { # $1=url $2=目标路径 $3=描述 $4=探测函数 $5=大小上限
    local url="$1" dest="$2" desc="${3:-文件}" probe="${4:-probe_url}" max="${5:-0}"
    local resolved attempt m part
    local -a attempts=() ordered=()

    if (( max == 0 )); then
        if [[ "$probe" == "probe_asset" ]]; then
            max=209715200
        else
            max=5242880
        fi
    fi

    if ! resolve_url "$url" "$probe"; then
        log_error "${desc}地址解析失败：${url}"
        return 1
    fi
    resolved="$resolved_url"

    # 首选源实际拉不动或内容不对时依次换备用源，成功后把结论记为
    # 本轮已验证，后续文件直接复用。已知直连不通时直连排最后，不白等。
    attempts+=("$resolved")
    if [[ "$use_cdn" == true ]]; then
        ordered=("${MIRRORS[@]}" "")
    else
        ordered=("" "${MIRRORS[@]}")
    fi
    for m in "${ordered[@]}"; do
        if [[ -n "$m" ]]; then
            [[ "${m}/${url}" == "$resolved" ]] || attempts+=("${m}/${url}")
        else
            [[ "$url" == "$resolved" ]] || attempts+=("$url")
        fi
    done

    # .part 用 mktemp 不可预测后缀：固定路径可被预埋符号链接截断目标
    part=$(mktemp "${dest}.part.XXXXXX" 2>/dev/null) || {
        log_error "${desc}无法创建临时文件：${dest}.part.*"
        return 1
    }
    tmp_files+=("$part")

    for attempt in "${attempts[@]}"; do
        if [[ "$attempt" != "$resolved" ]]; then
            log_warn "${desc}改用备用源重试"
        fi
        log_debug "下载地址：${desc} <- ${attempt}"
        if fetch_to "$attempt" "$part" "$max" && valid_download "$part" "$max"; then
            if ! mv -f -- "$part" "$dest"; then
                log_error "${desc}下载完成但移动到目标位置失败：${dest}"
                return 1
            fi
            url_prefix=""
            use_cdn=false
            for m in "${MIRRORS[@]}"; do
                if [[ "$attempt" == "${m}/${url}" ]]; then
                    url_prefix="$m"
                    use_cdn=true
                    break
                fi
            done
            source_decided=1
            source_decided_at="$SECONDS"
            if [[ "$attempt" != "$resolved" ]]; then
                log_success "${desc}已通过备用源下载完成"
            fi
            return 0
        fi
        rm -f -- "$part"
        part=$(mktemp "${dest}.part.XXXXXX" 2>/dev/null) || break
        tmp_files+=("$part")
    done

    source_decided=0
    rm -f -- "$part"
    log_error "${desc}下载失败"
    return 1
}

# 获取本机对外 IPv4：优先枚举全局地址，退回 ip route get。
# 跳过 TUN 与容器虚拟网卡，避免拿到无法访问的虚拟地址。
# 注意：TUN 模式下 `ip route get 1.1.1.1` 的 src 会返回 198.18.x.x 这类虚拟地址。
# （mihomo 的 Meta 网卡），直接使用会得到无法访问面板的错误 IP。
detect_network_info() {
    local iface cidr
    # 菜单每次重绘都会调用：10 秒内复用上次结果，避免重复 ip 枚举
    if [[ -n "$ipv4" ]] && (( SECONDS - network_info_at < 10 )); then
        return 0
    fi

    ipv4=""
    while read -r iface cidr; do
        [[ -n "$iface" && -n "$cidr" ]] || continue
        case "$iface" in
            lo|lo:*|Meta|meta|tun*|utun*|tap*|wg*|docker*|veth*|br-*|virbr*|cni*|flannel*)
                continue
                ;;
        esac
        ipv4="${cidr%%/*}"
        break
    done < <(ip -o -4 addr show scope global 2>/dev/null | awk '{print $2, $4}')

    # 枚举失败时退回路由查询（无 TUN 干扰时结果正确）
    if [[ -z "$ipv4" ]]; then
        ipv4=$(ip route get 1.1.1.1 2>/dev/null \
            | awk '{for (i = 1; i <= NF; i++) if ($i == "src") { print $(i + 1); exit }}' || true)
    fi
    [[ -n "$ipv4" ]] || ipv4="127.0.0.1"
    network_info_at="$SECONDS"
}

# 识别系统架构：uname -m → mihomo 资产架构标识，不支持的架构给出明确提示。
# 仅保留主流架构：x86_64 / i686 / aarch64 / armv7l / s390x。
# amd64 使用 compatible 变体，兼容不支持 v2/v3 指令集的老 CPU；
# arm64 官方无 compatible 变体；armv8l 是 32 位用户空间的 ARMv8，仍取 armv7 资产。
detect_arch() {
    arch_raw=$(uname -m)
    case "$arch_raw" in
        x86_64|amd64)          arch="amd64" ;;
        i386|i486|i586|i686)   arch="386" ;;
        aarch64|arm64)         arch="arm64" ;;
        armv8l|armv7l|armv7)   arch="armv7" ;;
        s390x)                 arch="s390x" ;;
        *)
            log_error "不支持的架构：${arch_raw}"
            log_error "支持：x86_64 i686 aarch64 armv7l s390x"
            return 1
            ;;
    esac
}

# 读取内核参数值，读取失败按 0 处理。
sysctl_get() {
    sysctl -n "$1" 2>/dev/null || printf '0'
}

# 开启 IPv4/IPv6 转发，并写入 sysctl 持久化文件。
# accept_ra=2：开启转发后内核默认不再接受路由器通告，靠 SLAAC 自动拿
# IPv6 地址的机器重启后会丢地址；设 2 表示转发与接受通告两不误。
check_ip_forward() {
    local pair key val pat persist_ok=true sysctl_dir

    # 持久化目录不可写时降级为仅本次生效，而不是直接崩溃。
    # 用目录可写性判断，避免像 `: >>"$SYSCTL_FILE"` 那样探测时反而创建空文件。
    sysctl_dir=$(dirname "$SYSCTL_FILE")
    if [[ ! -d "$sysctl_dir" || ! -w "$sysctl_dir" ]]; then
        persist_ok=false
        log_warn "无法写入 ${sysctl_dir}，IP 转发配置仅在本次运行生效"
    fi

    # 运行时值与持久化解耦：运行时已开启（如 Docker 宿主）只跳过 sysctl -w，
    # 持久化文件仍要写，否则卸载 docker 或重启后转发丢失
    for pair in "net.ipv4.ip_forward=1" "net.ipv6.conf.all.forwarding=1" \
        "net.ipv6.conf.all.accept_ra=2" "net.ipv6.conf.default.accept_ra=2"; do
        key="${pair%%=*}"
        val="${pair##*=}"
        if [[ "$(sysctl_get "$key")" == "$val" ]]; then
            log_info "${key} 已开启"
        elif ! sysctl -w "${key}=${val}" >/dev/null 2>&1; then
            log_warn "设置 ${key} 失败（内核不支持，或当前环境不允许修改，如非特权容器），已跳过"
            continue
        else
            log_success "${key} 已开启"
        fi
        # 用 POSIX 字符类，避免 BusyBox grep 不识别 \s
        pat="^[[:space:]]*${key//./\\.}[[:space:]]*=[[:space:]]*${val}[[:space:]]*$"
        if [[ "$persist_ok" == true ]] && \
           ! grep -Eq "$pat" "$SYSCTL_FILE" 2>/dev/null; then
            # 持久化失败只影响重启后的行为，本次运行已在上面生效，因此降级告警而不中断。
            if ! printf '%s=%s\n' "$key" "$val" >>"$SYSCTL_FILE" 2>/dev/null; then
                log_warn "写入 ${SYSCTL_FILE} 失败，${key} 仅在本次运行生效"
                persist_ok=false
            fi
        fi
    done

    if [[ "$persist_ok" == true ]]; then
        if ! sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1; then
            log_warn "重新加载 ${SYSCTL_FILE} 失败，请开机后手动确认转发配置"
        fi
    fi

    if [[ ! -e /dev/net/tun ]]; then
        log_warn "未检测到 /dev/net/tun，TUN 模式可能不可用"
    fi

    # 配置中的 tun.auto-redirect 依赖 nftables，缺失时启动会直接报错
    if ! command_exists nft || ! nft list ruleset >/dev/null 2>&1; then
        log_warn "未检测到可用的 nftables，若启动失败请将配置中的 tun.auto-redirect 改为 false"
    fi
}

# 按 init 系统执行 start / stop / restart
service_do() { # $1=start|stop|restart
    case "$init_sys" in
        systemd)
            if [[ "$1" == "restart" ]]; then
                systemctl daemon-reload >/dev/null 2>&1 || true
            fi
            systemctl "$1" mihomo
            ;;
        openrc)
            # 关闭锁描述符 9：supervise-daemon 的 supervisor 是常驻进程，
            # 继承了描述符就会一直占着运行锁，脚本退出后也进不来。
            # systemd 由 init 拉起服务、不继承描述符，无此问题。
            rc-service mihomo "$1" 9>&-
            ;;
        *)
            log_error "当前 init 系统不受支持"
            return 1
            ;;
    esac
}

# 按 init 系统启用或禁用开机自启。
service_enable_toggle() { # $1=enable|disable
    case "$init_sys" in
        systemd)
            # 单元文件可能刚写入，先重载再操作，避免按旧定义处理
            systemctl daemon-reload >/dev/null 2>&1 || true
            systemctl "$1" mihomo >/dev/null 2>&1
            ;;
        openrc)
            # 同 service_do：不把锁描述符 9 传给 OpenRC 的子进程
            if [[ "$1" == "enable" ]]; then
                rc-update add mihomo default >/dev/null 2>&1 9>&-
            else
                rc-update del mihomo >/dev/null 2>&1 9>&-
            fi
            ;;
        *)
            return 1
            ;;
    esac
}

# 判断服务是否处于运行状态。
service_is_active() {
    local pid=""
    case "$init_sys" in
        systemd)
            systemctl is-active --quiet mihomo
            ;;
        openrc)
            [[ -f /run/mihomo.pid ]] && pid=$(cat /run/mihomo.pid 2>/dev/null || true)
            [[ -n "$pid" && -d "/proc/${pid}" ]]
            ;;
        *)
            return 1
            ;;
    esac
}

# 等待服务进入运行状态：systemd 处于 activating 时 is-active 返回非 0，
# 启动稍慢就被单次判定为失败会导致配置被无谓回滚，故改为轮询。
# 必须连续 10 次（0.2 秒间隔、跨度约 1.8 秒）都是运行中才算成功：Restart=always 下服务启动后很快崩溃时，
# 状态会在"启动中/运行中"之间来回跳，只看到一次运行中不能说明服务稳定。
wait_active() { # $1=最多等待秒数，默认 10
    local i ok=0 need=10 limit="${1:-10}" checks
    checks=$(( limit * 5 + need ))
    for ((i = 0; i < checks; i++)); do
        if service_is_active; then
            ok=$((ok + 1))
            if (( ok >= need )); then
                return 0
            fi
        else
            ok=0
        fi
        sleep 0.2 2>/dev/null || sleep 1
    done
    return 1
}

# 按 init 系统给出统一的日志查看命令，供启动失败提示复用。
log_view_cmd() {
    case "$init_sys" in
        openrc) printf '%s' 'logread | grep -i mihomo' ;;
        *)      printf '%s' 'journalctl -u mihomo -n 50' ;;
    esac
}

# 版本号既可能是 1.19.2 这类语义化版本，也可能是 alpha-<哈希> 这类构建标识，
# 因此只校验"可作为文件名且不含路径/引号/尖括号"，避免误杀合法版本。
valid_version() {
    local v="$1"
    [[ -n "$v" && ${#v} -le 64 ]] || return 1
    grep -Eq '^[0-9A-Za-z][0-9A-Za-z._-]*$' <<<"$v"
}

# 内核通道 → 界面显示名（中文 + 英文代号）。
channel_name() { # $1=通道 → 显示名
    [[ "$1" == "alpha" ]] && printf '测试版（alpha）' || printf '正式版（stable）'
}

# 获取测试版版本号。
fetch_alpha_version() { # --fail + 格式校验；失败时排除刚失败的源重试一次
    local v="" attempt failed_prefix exclude=""
    for attempt in 1 2; do
        if ! resolve_url "$MIHOMO_VERSION_URL" probe_url "$exclude"; then
            return 1
        fi
        failed_prefix="$url_prefix"
        v=$(http_get "$resolved_url" 10 30) || v=""
        v=$(printf '%s' "$v" | tr -d '[:space:]')
        if valid_version "$v"; then
            printf '%s' "$v"
            return 0
        fi
        # 排除刚失败的源再试：内容层坏源探测仍成功，不排除会重选同源
        if (( attempt == 1 )); then
            exclude="$failed_prefix"
            source_decided=0
            continue
        fi
        break
    done
    [[ -n "$v" ]] && log_error "获取到的版本号格式异常：${v}"
    return 1
}

# 正式版版本号：优先 api.github.com 的 tag_name（v1.2.3 → 1.2.3）。
# 该域名在部分网络下不可达，且未认证请求有 60 次/时的限流，
# 因此增加 releases/latest 的 302 Location 兜底（走 github.com 本体，镜像可代理）。
# 获取正式版版本号。
fetch_latest_version() { # 校验 null 与空值
    local v raw tag m
    # 直接请求、不先探测：先探测会让每次查询多花一次 API 配额（未认证 60 次/时）。
    raw=$(http_get "$MIHOMO_API" 10 30 2>/dev/null || true)
    if [[ -n "$raw" ]]; then
        v=$(printf '%s' "$raw" | jq -r '.tag_name // empty' 2>/dev/null || true)
        v=${v#v}
        if [[ -n "$v" && "$v" != "null" ]] && valid_version "$v"; then
            printf '%s' "$v"
            return 0
        fi
    fi

    log_info "API 不可用，改用 releases/latest 重定向获取版本号..."
    tag=$(http_redirect "https://github.com/MetaCubeX/mihomo/releases/latest" 20)
    if [[ -z "$tag" ]]; then
        for m in "${MIRRORS[@]}"; do
            tag=$(http_redirect "${m}/https://github.com/MetaCubeX/mihomo/releases/latest" 20)
            [[ -n "$tag" ]] && break
        done
    fi
    tag=${tag##*/}
    tag=${tag#v}
    if [[ -z "$tag" ]] || ! valid_version "$tag"; then
        log_error "获取正式版版本号失败（API 与重定向均不可用，可能触发 GitHub 限流）"
        return 1
    fi
    printf '%s' "$tag"
}

# 生成候选资产基名（不含 .gz），按优先级逐行输出。
# 两种通道的命名差异：
#   正式版 mihomo-linux-amd64-compatible-v<版本>
#   测试版 mihomo-linux-amd64-compatible-alpha-<哈希>
# amd64 优先 compatible 变体（兼容不支持 v2/v3 指令集的老 CPU），
# 官方未发布该变体时回退到普通 amd64；arm64 无 compatible 变体，
# 其余架构同样不带该后缀。
binary_asset_candidates() {
    if [[ "$arch" == "amd64" ]]; then
        if [[ "$channel" == "alpha" ]]; then
            printf 'mihomo-linux-amd64-compatible-%s\n' "$version"
            printf 'mihomo-linux-amd64-%s\n' "$version"
        else
            printf 'mihomo-linux-amd64-compatible-v%s\n' "$version"
            printf 'mihomo-linux-amd64-v%s\n' "$version"
        fi
        return 0
    fi
    if [[ "$channel" == "alpha" ]]; then
        printf 'mihomo-linux-%s-%s\n' "$arch" "$version"
    else
        printf 'mihomo-linux-%s-v%s\n' "$arch" "$version"
    fi
}

# 资产下载地址：正式版走 /v<版本>/，测试版走 /Prerelease-Alpha/
binary_asset_url() { # $1=资产文件名
    if [[ "$channel" == "alpha" ]]; then
        printf '%s/Prerelease-Alpha/%s' "$MIHOMO_RELEASE" "$1"
    else
        printf '%s/v%s/%s' "$MIHOMO_RELEASE" "$version" "$1"
    fi
}

# 二进制自检：ELF 魔数 + 可执行。
verify_binary() {
    local bin="$1" magic
    [[ -f "$bin" ]] || { log_error "文件不存在：${bin}"; return 1; }
    magic=$(head -c 4 "$bin" 2>/dev/null | od -An -tx1 | tr -d ' \n')
    if [[ "$magic" != "7f454c46" ]]; then
        log_error "下载内容不是有效的 ELF 可执行文件（可能是错误页）"
        return 1
    fi
    if ! "$bin" -v >/dev/null 2>&1; then
        log_error "二进制无法在当前架构上运行"
        return 1
    fi
}

# 从 GitHub Release API 取正式版资产的官方 SHA256（asset.digest，形如 "sha256:..."）。
# 上游正式版并未发布 checksums.txt，这是当前唯一权威的校验值来源，且与二进制同源。
# 仅用于正式版；测试版仍走 Prerelease-Alpha/checksums.txt。
# 输出小写十六进制摘要；jq 缺失、API 不可达、字段为空时输出空串。
fetch_asset_digest() { # $1=资产名（如 mihomo-linux-amd64-compatible-v<版本>.gz）
    local name="$1" raw d
    command_exists jq || return 0

    # 校验值必须直连官方 API 获取：经镜像取等于让镜像自己证明自己。
    raw=$(http_get "${MIHOMO_API_TAGS}/v${version}" 10 30 2>/dev/null || true)
    [[ -n "$raw" ]] || return 0

    d=$(printf '%s' "$raw" | jq -r --arg n "$name" \
        '.assets[]? | select(.name == $n) | .digest // empty' 2>/dev/null | head -n1 || true)
    d="${d#sha256:}"
    [[ "$d" =~ ^[0-9a-fA-F]{64}$ ]] || return 0
    printf '%s' "${d,,}"
}

# 完整性校验：两个内核通道各有各的权威来源，互不影响。
#   正式版 → GitHub API 的 asset.digest（上游未发布 checksums.txt）
#   测试版 → Prerelease-Alpha/checksums.txt（沿用原方案）
# 两者都不可用时降级为告警而不阻断安装，避免镜像/限流导致装不上。
verify_checksum() { # $1=本地文件 $2=资产文件名（如 mihomo-linux-amd64-compatible-v<版本>.gz）
    local file="$1" name="$2" sums_url="" sums="" expect="" actual="" tool=""

    if command_exists sha256sum; then
        tool="sha256sum"
    elif command_exists shasum; then
        tool="shasum"
    elif command_exists openssl; then
        tool="openssl"
    else
        log_warn "未找到 SHA256 校验工具，跳过完整性校验"
        return 0
    fi

    if [[ "$channel" == "alpha" ]]; then
        # 测试版：上游 Prerelease-Alpha 提供 checksums.txt，沿用原方案，不做改动
        sums_url="${MIHOMO_RELEASE}/Prerelease-Alpha/checksums.txt"
        local attempt failed_prefix exclude=""
        for attempt in 1 2; do
            if (( attempt == 1 )); then
                sums=$(http_get "$sums_url" 8 30 2>/dev/null || true)
                failed_prefix=""
            elif resolve_url "$sums_url" probe_url "$exclude" 2>/dev/null; then
                failed_prefix="$url_prefix"
                sums=$(http_get "$resolved_url" 8 30 2>/dev/null || true)
                if [[ -n "$sums" && "$resolved_url" != "$sums_url" ]]; then
                    log_warn "checksums.txt 直连取不到，改从镜像获取：只能防下载损坏，不能防镜像被篡改"
                fi
            else
                sums=""
            fi
            if [[ -n "$sums" ]]; then
                expect=$(printf '%s\n' "$sums" | awk -v n="$name" '
                    {
                        sub(/\r$/, "")
                        f = $NF
                        sub(/^\*/, "", f)
                        sub(/^\.\//, "", f)
                        if (f == n) { print tolower($1); exit }
                    }
                ')
            fi
            [[ -n "$expect" ]] && break
            # 取不到或内容不对（错误页）：排除刚失败的源换源重试，
            # 能拿到就不跳过校验；复用坏源探测仍成功，不排除会重选同源
            if (( attempt == 1 )); then
                if (( source_decided )); then
                    exclude="$url_prefix"
                    source_decided=0
                else
                    exclude="$failed_prefix"
                fi
                sums=""
                continue
            fi
            break
        done
        if [[ -z "$expect" ]]; then
            log_warn "无法获取 checksums.txt，跳过完整性校验"
            return 0
        fi
    else
        # 正式版：上游不发布 checksums.txt，直接用 GitHub API 的 asset digest
        expect=$(fetch_asset_digest "$name" 2>/dev/null || true)
        if [[ -z "$expect" ]]; then
            log_warn "无法获取官方校验值（GitHub API 的 asset digest 不可用），已跳过 SHA256 校验"
            return 0
        fi
    fi

    case "$tool" in
        sha256sum) actual=$(sha256sum "$file" 2>/dev/null | awk '{print $1}') ;;
        shasum)    actual=$(shasum -a 256 "$file" 2>/dev/null | awk '{print $1}') ;;
        openssl)   actual=$(openssl dgst -sha256 "$file" 2>/dev/null | awk '{print $NF}') ;;
    esac

    if [[ "$actual" != "$expect" ]]; then
        log_error "SHA256 校验失败：期望 ${expect}，实际 ${actual:-<空>}"
        return 1
    fi
    log_success "SHA256 校验通过"
}

# 回滚二进制到备份：失败时给出可手动执行的恢复命令，避免"已回滚"的错觉，
# 也避免 set -e 在回滚中途退出（那会让终端提示与实际状态不一致）。
rollback_binary() { # $1=备份路径
    local bak="$1"
    if cp -f -- "$bak" "$BIN_FILE" && chmod +x "$BIN_FILE"; then
        log_warn "已回滚到原二进制：${bak}"
        return 0
    fi
    log_error "回滚失败，请手动恢复：cp -f ${bak} ${BIN_FILE} && chmod +x ${BIN_FILE}"
    return 1
}

# 原子写版本记录：先写同目录临时文件再 mv 覆盖，写失败时旧记录保持完整，
# 不会出现二进制已换新、记录却写一半的情况。调用方须在全部步骤成功后才调用。
write_version_file() { # $1=版本号
    local tmp
    tmp=$(mktemp "${ROOT_DIR}/.version.XXXXXX" 2>/dev/null) || return 1
    tmp_files+=("$tmp")
    if ! printf '%s\n' "$1" >"$tmp" 2>/dev/null; then
        rm -f -- "$tmp"
        return 1
    fi
    mv -f -- "$tmp" "$VERSION_FILE" 2>/dev/null
}

# 安装二进制，带旧版本备份、失败回滚，以及"原来在跑就重新拉起"。
install_binary() { # $1=新二进制路径
    local src="$1" bak="${BIN_FILE}.bak" was_running=0 had_old=0

    if [[ -f "$BIN_FILE" ]]; then
        had_old=1
        # 备份失败就中止：没有可回滚的旧二进制时不替换，当前版本保持不动
        if ! cp -f -- "$BIN_FILE" "$bak"; then
            log_error "备份旧二进制失败，已中止替换（当前版本未改动）"
            return 1
        fi
        if service_is_active; then
            was_running=1
        fi
        service_do stop >/dev/null 2>&1 || true
    fi
    if ! mv -f -- "$src" "$BIN_FILE"; then
        log_error "替换二进制失败"
        # 全新安装没有旧二进制可回滚，此时只提示失败，不打印无意义的恢复命令
        if (( had_old )); then
            rollback_binary "$bak" || true
            if (( was_running )); then
                service_do start >/dev/null 2>&1 || true
            fi
        fi
        return 1
    fi
    if ! chmod +x "$BIN_FILE"; then
        log_error "设置可执行权限失败：${BIN_FILE}"
        if (( had_old )); then
            rollback_binary "$bak" || true
            if (( was_running )); then
                service_do start >/dev/null 2>&1 || true
            fi
        fi
        return 1
    fi
    # 版本记录最后写：写失败说明磁盘/权限异常，回滚旧二进制使记录与实际一致
    if ! write_version_file "$version"; then
        log_error "写入版本记录失败：${VERSION_FILE}"
        if (( had_old )); then
            rollback_binary "$bak" || true
            if (( was_running )); then
                service_do start >/dev/null 2>&1 || true
            fi
        fi
        return 1
    fi

    # 覆盖安装时原服务是运行中的：先按现有配置拉起来，避免后续步骤失败后机器一直停服；
    # 配置写入成功后还会再重启一次，多这一次重启不影响结果。
    if (( was_running )); then
        service_do start >/dev/null 2>&1 || log_warn "按现有配置启动失败，将在写入配置后再试一次"
    fi
}

# 下载、校验并安装 mihomo 内核。
# 下载并校验 mihomo 二进制，解压到安装目录。
# 依赖全局 channel / arch（调用前须先 detect_arch）；$1=调用方已查到的版本号（可选，
# 传入则不再重复查询）；成功时写入全局 version 与 base（资产名），返回 0
fetch_mihomo_binary() { # $1=已查到的版本号（可选）
    local -a cands=()
    local c url gz
    base=""

    if [[ -n "${1:-}" ]]; then
        version="$1"
    elif [[ "$channel" == "alpha" ]]; then
        version=$(fetch_alpha_version) || { log_error "获取测试版版本号失败，请检查网络"; return 1; }
    else
        version=$(fetch_latest_version) || { log_error "获取正式版版本号失败，请检查网络"; return 1; }
    fi
    log_info "获取内核版本：${version}，$(channel_name "$channel")"

    while IFS= read -r c; do
        [[ -n "$c" ]] && cands+=("$c")
    done < <(binary_asset_candidates)

    if (( ${#cands[@]} == 0 )); then
        log_error "不支持的架构：${arch_raw}"
        return 1
    fi

    # 逐个候选探测：amd64 先试 compatible 变体，未发布时回退普通变体
    for c in "${cands[@]}"; do
        url=$(binary_asset_url "${c}.gz")
        if asset_exists "$url"; then
            base="$c"
            break
        fi
    done
    if [[ -z "$base" ]]; then
        log_error "未找到匹配当前架构（${arch_raw}）的安装包"
        log_error "候选：${cands[*]}"
        log_error "amd64 已同时尝试 compatible 与普通变体，仍失败说明该版本未发布此架构资产"
        return 1
    fi
    log_info "匹配资产：${base}.gz"

    url=$(binary_asset_url "${base}.gz")
    gz="${ROOT_DIR}/${base}.gz"

    pick_fastest_source "$url" || return 1
    log_info "开始下载 mihomo ${version} 二进制..."
    download_file "$url" "$gz" "mihomo 二进制" probe_asset || return 1

    if ! verify_checksum "$gz" "${base}.gz"; then
        rm -f -- "$gz"
        return 1
    fi
    if ! gzip -t "$gz" 2>/dev/null; then
        rm -f -- "$gz"
        log_error "压缩包完整性校验失败"
        return 1
    fi
    gunzip -f "$gz" || { log_error "解压失败"; return 1; }

    if [[ ! -f "${ROOT_DIR}/${base}" ]]; then
        log_error "解压后未找到可执行文件：${base}"
        return 1
    fi
    chmod +x "${ROOT_DIR}/${base}"
    if ! verify_binary "${ROOT_DIR}/${base}"; then
        rm -f -- "${ROOT_DIR}/${base}"
        return 1
    fi

    # 新内核必须能解析现有配置；现有配置本身不合法时不阻断升级
    if [[ -f "$CONFIG_FILE" ]] && "$BIN_FILE" -d "$ROOT_DIR" -t -f "$CONFIG_FILE" >/dev/null 2>&1; then
        if ! "${ROOT_DIR}/${base}" -d "$ROOT_DIR" -t -f "$CONFIG_FILE" >/dev/null 2>&1; then
            log_error "新内核无法解析现有配置，已中止（当前版本未改动）"
            rm -f -- "${ROOT_DIR}/${base}"
            return 1
        fi
    fi
    return 0
}

# 安装 mihomo 二进制：下载校验通过后替换到安装目录。
download_mihomo_binary() {
    # 安装路径没有预查版本号，传空让 fetch_mihomo_binary 自己查询
    fetch_mihomo_binary "" || return 1
    install_binary "${ROOT_DIR}/${base}" || return 1
    log_success "mihomo 二进制已就绪"
}

# 下载并安装 systemd / OpenRC 服务文件。
install_service() {
    local dest url
    case "$init_sys" in
        systemd)
            dest="$SERVICE_SYSTEMD"
            url="$SERVICE_URL_SYSTEMD"
            ;;
        openrc)
            dest="$SERVICE_OPENRC"
            url="$SERVICE_URL_OPENRC"
            ;;
        *)
            log_warn "无法识别 init 系统，跳过服务配置"
            log_warn "请手动创建服务，或直接运行：${BIN_FILE} -d ${ROOT_DIR}"
            return 0
            ;;
    esac

    # 先下载到同目录临时文件并校验，通过后才原子替换：
    # 上游文件异常时旧单元保持不动，也不会把坏文件留在系统里
    local tmp
    tmp=$(mktemp "$(dirname "$dest")/.svc.XXXXXX")
    tmp_files+=("$tmp")
    if ! download_file "$url" "$tmp" "系统服务文件"; then
        rm -f -- "$tmp"
        return 1
    fi

    case "$init_sys" in
        systemd)
            if ! grep -q '^\[Unit\]' "$tmp"; then
                log_error "systemd 单元文件格式异常，已保留原文件"
                rm -f -- "$tmp"
                return 1
            fi
            chmod 644 "$tmp"
            ;;
        openrc)
            if ! grep -q '^#!' "$tmp"; then
                log_error "OpenRC 服务文件格式异常，已保留原文件"
                rm -f -- "$tmp"
                return 1
            fi
            chmod 755 "$tmp"
            ;;
    esac

    if ! mv -f -- "$tmp" "$dest"; then
        log_error "写入 ${dest} 失败（原文件保持不变）"
        rm -f -- "$tmp"
        return 1
    fi

    log_success "系统服务已安装：${dest}"
    service_enable_toggle enable || log_warn "启用开机自启失败"
}

# 下载并安装管理面板（zashboard），失败只告警不影响内核。
# 压缩包来自网络：解压前先查条目清单，拒绝绝对路径、.. 与符号链接条目，
# 避免把指向系统目录的链接当面板装上、或解压时顺着链接写到外面；
# 新面板先暂存校验，成功后才与旧目录交换，失败时旧面板保持可用。
install_webui() {
    local zip="${ROOT_DIR}/gh-pages.zip"
    local tmpdir="${ROOT_DIR}/.webui-tmp"
    local stage="${ROOT_DIR}/.ui-new" old_ui="${ROOT_DIR}/.ui-old"
    local -a dirs=()
    local listing entry details

    log_info "开始下载管理面板..."
    download_file "$WEBUI_URL" "$zip" "管理面板" probe_asset || return 1

    # 条目清单：-Z1 列文件名查路径穿越，-Z -l 的权限列查符号链接（l 开头）。
    # 旧版 unzip 不支持 -Z 时退回 -l 解析；清单取不到就拒绝安装，不盲目解压。
    if ! listing=$(unzip -Z1 "$zip" 2>/dev/null); then
        listing=$(unzip -l "$zip" 2>/dev/null | awk 'NR > 3 && NF >= 4 { print $4 }') || listing=""
    fi
    if [[ -z "$listing" ]]; then
        rm -f -- "$zip"
        log_error "面板压缩包无法读取条目清单，已放弃安装"
        return 1
    fi
    while IFS= read -r entry; do
        case "$entry" in
            /*|../*|*/../*|*/..)
                rm -f -- "$zip"
                log_error "面板压缩包含不安全路径条目：${entry}，已放弃安装"
                return 1
                ;;
        esac
    done <<<"$listing"
    details=$(unzip -Z -l "$zip" 2>/dev/null) || true
    # 解压总大小上限防 zip 炸弹：面板正常几 MB，200MB 已是宽放
    local total_size
    total_size=$(awk '$1 ~ /^[0-9]+$/ && $NF !~ /files$/ { sum += $1 } END { print sum + 0 }' <<<"$details")
    if [[ "$total_size" =~ ^[0-9]+$ ]] && (( total_size > 209715200 )); then
        rm -f -- "$zip"
        log_error "面板压缩包解压后过大（${total_size} 字节），已放弃安装"
        return 1
    fi
    if grep -q '^l' <<<"$details"; then
        rm -f -- "$zip"
        log_error "面板压缩包含符号链接条目，已放弃安装"
        return 1
    fi

    rm -rf -- "$tmpdir"
    if ! unzip -oq "$zip" -d "$tmpdir"; then
        rm -f -- "$zip"
        rm -rf -- "$tmpdir"
        log_error "面板压缩包解压失败"
        return 1
    fi
    rm -f -- "$zip"

    # 解压后再兜底查一遍符号链接（清单解析漏掉时仍能拦住）
    if [[ -n "$(find "$tmpdir" -type l -print -quit 2>/dev/null)" ]]; then
        rm -rf -- "$tmpdir"
        log_error "面板压缩包含符号链接，已放弃安装"
        return 1
    fi

    shopt -s nullglob
    dirs=("${tmpdir}"/*-gh-pages)
    shopt -u nullglob

    if (( ${#dirs[@]} == 0 )) || [[ ! -d "${dirs[0]}" || -L "${dirs[0]}" \
        || ! -f "${dirs[0]}/index.html" ]]; then
        rm -rf -- "$tmpdir"
        log_error "面板压缩包结构异常，未找到含 index.html 的 gh-pages 目录"
        return 1
    fi

    # 先暂存新目录并设好权限，全部成功后才交换，旧面板最后才删
    rm -rf -- "$stage" "$old_ui"
    if ! mv -f -- "${dirs[0]}" "$stage"; then
        rm -rf -- "$tmpdir" "$stage"
        log_error "面板目录安装失败（旧面板未改动）"
        return 1
    fi
    rm -rf -- "$tmpdir"
    chmod -R a+rX "$stage"
    if [[ -e "${ROOT_DIR}/ui" ]]; then
        mv -f -- "${ROOT_DIR}/ui" "$old_ui" || { rm -rf -- "$stage"; log_error "面板目录安装失败（旧面板未改动）"; return 1; }
    fi
    if ! mv -f -- "$stage" "${ROOT_DIR}/ui"; then
        # 交换失败：把旧面板搬回来
        [[ -e "$old_ui" ]] && mv -f -- "$old_ui" "${ROOT_DIR}/ui" 2>/dev/null || true
        rm -rf -- "$stage"
        log_error "面板目录安装失败（已恢复旧面板）"
        return 1
    fi
    rm -rf -- "$old_ui"
    log_success "管理面板已安装"
}

# 下载校验并安装管理脚本 mihomo.sh
install_manager() {
    local tmp
    tmp=$(mktemp /tmp/mihomo-sh.XXXXXX)
    tmp_files+=("$tmp")

    log_info "开始下载管理脚本..."
    download_file "$SHELL_URL" "$tmp" "管理脚本" || return 1

    # 替换前必须校验，避免把错误页写成管理脚本
    if ! bash -n "$tmp" 2>/dev/null; then
        log_error "管理脚本语法校验失败，已放弃安装（现有脚本保持不变）"
        return 1
    fi
    if ! grep -q '^#!' "$tmp"; then
        log_error "管理脚本缺少 shebang，已放弃安装"
        return 1
    fi

    if ! atomic_install "$tmp" "$SHELL_FILE" 755; then
        log_error "写入 ${SHELL_FILE} 失败（现有脚本保持不变）"
        return 1
    fi
    hash -r 2>/dev/null || true
    log_success "管理脚本已安装：${SHELL_FILE}"
}

# 备份当前配置，固定覆盖同一份 .bak，不累积时间戳文件。
# keep_existing=0（覆盖安装时选择不保留）时跳过备份，直接返回 0。
backup_config() {
    local bak="${CONFIG_FILE}.bak"
    (( keep_existing )) || return 0
    [[ -f "$CONFIG_FILE" ]] || return 0
    # 先写临时文件再原子替换：复制失败/断电时旧备份保持完整
    if ! atomic_install "$CONFIG_FILE" "$bak" 600; then
        log_error "配置备份失败，已中止写入"
        return 1
    fi
    printf '%s' "$bak"
}

# 锚定 proxy-providers 段统计订阅数量。
count_providers() { # $1=文件，缺省为当前配置
    local file="${1:-$CONFIG_FILE}"
    # 文件缺失时直接返回 0：awk 打不开文件会报错并以非 0 退出，调用点会被误判为失败
    [[ -f "$file" ]] || { printf '0'; return 0; }
    awk -v re_pp="$RE_PROXY_PROVIDERS" '
        $0 ~ re_pp { f = 1; next }
        f && /^[^[:space:]#]/            { f = 0 }
        f && /^[[:space:]]+provider_[0-9]+:/ { c++ }
        END { print c + 0 }
    ' "$file"
}

# 交互收集单个机场信息，输出 provider 配置块。
read_subscription() { # $1=序号
    local idx="$1" url name
    while true; do
        read_input url "${COLOR_CYAN}请输入第 ${idx} 个机场的订阅链接: ${COLOR_RESET}"
        if [[ -z "$url" ]]; then
            log_warn "订阅链接不能为空"
            continue
        fi
        if ! grep -Eq '^https?://[^[:space:]"]+$' <<<"$url"; then
            log_warn "订阅链接格式不正确（需以 http:// 或 https:// 开头，且不含空格与引号）"
            continue
        fi
        break
    done
    read_input name "${COLOR_CYAN}请输入机场名称（留空使用默认名）: ${COLOR_RESET}"
    [[ -z "$name" ]] && name="机场${idx}"

    printf '  provider_%02d:\n' "$idx"
    printf '    url: "%s"\n' "$(sanitize_yaml "$url")"
    printf '    type: http\n'
    printf '    interval: 86400\n'
    printf '    health-check: {enable: true, url: "https://www.gstatic.com/generate_204", interval: 300}\n'
    printf '    override:\n'
    printf '      additional-prefix: "[%s]"\n' "$(sanitize_yaml "$name")"
}

# 用 mihomo 自身校验配置，失败时打印原因。
config_test() { # $1=配置文件
    local out
    if ! out=$("$BIN_FILE" -d "$ROOT_DIR" -t -f "$1" 2>&1); then
        printf '%s\n' "$out" | tail -n 20 >&2
        return 1
    fi
    return 0
}

# 把 provider 块写入 src，结果输出到 dst，带数量校验。
# 已有 proxy-providers 段时追加到段末，并把整段缩进重排为 2/4/6 的规范层级、
# 去掉段内空行，保证多次追加后条目始终连续且彼此对齐；
# 仅有 # 机场配置 标记时补全段头；两者皆无则追加到文件末尾。
# 三个分支都会顺带清掉 CR，避免 Windows 编辑过的配置把 \r 带进 YAML 值。
# 注意：必须接收文件路径而非 stdin —— 管道会让函数在子 shell 中执行，
# 导致 tmp_files 无法被 trap 清理。
inject_providers() { # $1=块文件 $2=源配置 $3=输出文件
    local block_file="$1" src="$2" dst="$3" before after dup

    if [[ ! -s "$block_file" ]]; then
        log_error "没有可写入的订阅内容"
        return 1
    fi

    before=$(count_providers "$src")

    if grep -Eq "$RE_PROXY_PROVIDERS" "$src"; then
        # 追加到段末，并把整段重排为规范缩进（provider 键 2 空格、子键 4 空格、
        # additional-prefix 6 空格），段内空行一律去掉。
        # 这样无论原文件是脚本生成还是手工编辑过缩进，追加后都能与既有条目对齐，
        # 也不会出现段头与下一个顶层键之间的空行被夹到两个 provider 之间。
        awk -v re_pp="$RE_PROXY_PROVIDERS" -v bf="$block_file" '
            function lead(s,    n) {
                n = 0
                while (substr(s, n + 1, 1) == " ") n++
                return n
            }
            # 按缩进单位重算：键统一到 2 空格，子层按 (2,4,6,...) 逐级归一
            function reindent(s, ind, unit,    cur, n) {
                cur = lead(s)
                if (cur <= ind) return s
                n = int((cur - ind) / unit) * 2
                return sprintf("%" (2 + n) "s%s", "", substr(s, cur + 1))
            }
            { sub(/\r$/, ""); lines[NR] = $0 }
            END {
                s = 0; e = 0
                for (i = 1; i <= NR; i++) {
                    if (s == 0 && lines[i] ~ re_pp) { s = i; continue }
                    if (s > 0 && lines[i] ~ /^[^[:space:]#]/) { e = i; break }
                }
                if (s == 0) { for (i = 1; i <= NR; i++) print lines[i]; exit }
                if (e == 0) e = NR + 1

                for (i = 1; i < s; i++) print lines[i]
                print "proxy-providers:"

                nb = 0
                for (i = s + 1; i < e; i++) {
                    ln = lines[i]
                    if (ln ~ /^[[:space:]]*$/) continue
                    if (ln ~ /^[[:space:]]*provider_[0-9]+:/) {
                        nb++
                        blk[nb, 0] = ln
                        cnt[nb] = 1
                    } else if (nb == 0) {
                        pre[++np] = ln
                    } else {
                        blk[nb, cnt[nb]] = ln
                        cnt[nb]++
                    }
                }
                for (i = 1; i <= np; i++) print pre[i]
                for (b = 1; b <= nb; b++) {
                    ind = lead(blk[b, 0])
                    unit = 0
                    for (j = 1; j < cnt[b]; j++) {
                        c = lead(blk[b, j])
                        if (c > ind && (unit == 0 || c - ind < unit)) unit = c - ind
                    }
                    if (unit <= 0) unit = 2
                    print "  " substr(blk[b, 0], ind + 1)
                    for (j = 1; j < cnt[b]; j++) print reindent(blk[b, j], ind, unit)
                }
                while ((getline line < bf) > 0) {
                    sub(/\r$/, "", line)
                    if (line ~ /^[[:space:]]*$/) continue
                    print line
                }
                close(bf)
                # 段内不空行，但保留与下一个顶层键之间的一个空行作为分隔
                if (e <= NR) print ""
                for (i = e; i <= NR; i++) print lines[i]
            }
        ' "$src" >"$dst"
    elif grep -q '^# 机场配置' "$src"; then
        awk -v bf="$block_file" '
            /^# 机场配置/ {
                sub(/\r$/, "")
                print
                print "proxy-providers:"
                while ((getline line < bf) > 0) {
                    sub(/\r$/, "", line)
                    if (line ~ /^[[:space:]]*$/) continue
                    print line
                }
                close(bf)
                skip = 1
                next
            }
            # 吞掉原有空行，改为在块后补一个空行，与"追加"分支的输出保持一致
            skip && /^[[:space:]]*$/ { next }
            {
                if (skip) { print ""; skip = 0 }
                sub(/\r$/, ""); print
            }
        ' "$src" >"$dst"
        # 默认配置本就没有 proxy-providers 段，走标记分支是正常路径，不提示
    else
        awk -v bf="$block_file" '
            { sub(/\r$/, ""); print }
            END {
                print ""
                print "proxy-providers:"
                while ((getline line < bf) > 0) {
                    sub(/\r$/, "", line)
                    if (line ~ /^[[:space:]]*$/) continue
                    print line
                }
                close(bf)
            }
        ' "$src" >"$dst"
        log_warn "配置中既无 proxy-providers 段也无标记，已追加到文件末尾"
    fi

    if ! grep -Eq "$RE_PROXY_PROVIDERS" "$dst"; then
        log_error "写入失败：结果中缺少 proxy-providers 段"
        return 1
    fi

    # 数量校验看不出重复键：同名 provider 会写出两份并互相覆盖，必须单独拦一次。
    dup=$(awk -v re_pp="$RE_PROXY_PROVIDERS" '
        $0 ~ re_pp { f = 1; next }
        f && /^[^[:space:]#]/            { f = 0 }
        f && /^[[:space:]]+provider_[0-9]+:/ {
            if (seen[$1]++) { print $1; exit }
        }
    ' "$dst")
    if [[ -n "$dup" ]]; then
        log_error "写入失败：订阅键重复（${dup}），已中止"
        return 1
    fi

    after=$(count_providers "$dst")
    if (( after <= before )); then
        log_error "写入失败：订阅数量未增加（${before} → ${after}）"
        return 1
    fi
    return 0
}

# 回滚配置到备份：走 atomic_install 原子替换，不原地截断正式配置，
# 中途中断也不会留下半份文件。失败时给出可手动执行的恢复命令。
rollback_config() { # $1=备份路径
    local bak="$1"
    if atomic_install "$bak" "$CONFIG_FILE" 600; then
        log_warn "已回滚到备份：${bak}"
        return 0
    fi
    log_error "回滚失败，请手动恢复：cp -f ${bak} ${CONFIG_FILE}"
    return 1
}

# 校验 + 重启 + 失败回滚。
apply_config() { # $1=备份路径
    local bak="${1:-}"
    if ! config_test "$CONFIG_FILE"; then
        log_error "配置校验未通过"
        if [[ -n "$bak" && -f "$bak" ]]; then
            rollback_config "$bak" || true
        fi
        return 1
    fi

    # init 未知（如 runit/s6 系统）时无法托管服务，只保证配置有效。
    # 缺少此分支会让 service_do 返回 1，导致每次写配置都被误判为失败并回滚。
    if [[ "$init_sys" == "unknown" ]]; then
        log_warn "未识别 init 系统，跳过服务重启"
        log_warn "请手动重启使配置生效：${BIN_FILE} -d ${ROOT_DIR}"
        return 0
    fi

    if ! service_do restart; then
        log_error "服务重启失败"
        if [[ -n "$bak" && -f "$bak" ]]; then
            rollback_config "$bak" || true
            # 回滚后的重启属于失败补救：此处失败不再覆盖上面的原始错误，只由调用方返回失败。
            service_do restart >/dev/null 2>&1 || true
        fi
        return 1
    fi
    if ! wait_active 10; then
        log_error "服务未处于运行状态"
        log_error "排查：$(log_view_cmd)"
        if [[ -n "$bak" && -f "$bak" ]]; then
            rollback_config "$bak" || true
            # 回滚后的重启属于失败补救：此处失败不再覆盖上面的原始错误，只由调用方返回失败。
            service_do restart >/dev/null 2>&1 || true
        fi
        return 1
    fi
    log_success "配置已生效，服务运行中"
}

# 面板鉴权：远程配置不含 secret，而 external-controller 默认监听 0.0.0.0:9090，
# 不加密钥等于把控制 API 无鉴权开放给所有能访问该端口的设备，因此是否启用由用户决定。
ask_secret() {
    # 非交互（管道安装）时无法询问，默认启用密钥，避免面板无鉴权暴露
    if ! is_interactive; then
        secret_enabled=1
        log_info "非交互环境，面板密钥默认启用"
        return 0
    fi
    if confirm "是否为面板启用密钥鉴权？(Y/n):" "y"; then
        secret_enabled=1
    else
        secret_enabled=0
        warn_secret_disabled
    fi
}

# 未启用密钥时的统一警告，安装、重置、禁用三处共用。
# 只提示监听范围，不拼访问地址：访问地址由状态面板的「面板地址」给出，
# 避免探测不到本机 IPv4 时把回环地址当成对外地址显示。
warn_secret_disabled() {
    local host port disp
    read -r host port <<<"$(controller_parts)"
    disp="${host:-0.0.0.0}"
    # 通配监听在配置里写作 ::，展示时补回方括号，避免拼成 :::9090
    [[ "$disp" == "::" ]] && disp="[::]"

    log_warn "面板未启用密钥鉴权"
    case "$host" in
        ""|0.0.0.0)
            log_warn "  监听地址 ${disp}:${port}（所有 IPv4 网卡）"
            ;;
        "::")
            log_warn "  监听地址 ${disp}:${port}（所有 IPv6 网卡）"
            ;;
        *)
            log_warn "  监听地址 ${disp}:${port}（仅该地址）"
            ;;
    esac
    log_warn "  可访问该端口的设备可能直接管理 mihomo。"
    log_warn "  公网访问能力取决于防火墙、安全组及网络路由。"
    log_warn "  建议启用密钥鉴权或限制访问来源。"
}

# 读取配置中的面板密钥，仅在非空时输出。
# 按 YAML 引号规则还原：双引号解析转义序列（\" \\ \n 等），单引号把两个
# 单引号还原为一个；否则沿用旧密钥时 'a"b' 会被读错、写回时写成非法 YAML。
read_controller_secret() { # $1=配置文件
    local q=$'\x27'
    awk -v q="$q" '
        function hexval(c) { return index("0123456789abcdef", tolower(c)) - 1 }
        /^secret:[[:space:]]*/ {
            v = $0
            sub(/^secret:[[:space:]]*/, "", v)
            sub(/[[:space:]]+$/, "", v)
            c = substr(v, 1, 1)
            if (c == "\"") {
                # 双引号：逐字解析转义，取到未转义的结束引号为止，行尾注释丢弃
                out = ""; i = 2; n = length(v)
                while (i <= n) {
                    ch = substr(v, i, 1)
                    if (ch == "\"") break
                    if (ch == "\\" && i < n) {
                        e = substr(v, i + 1, 1); i += 2
                        if (e == "n") out = out "\n"
                        else if (e == "t") out = out "\t"
                        else if (e == "r") out = out "\r"
                        else if (e == "b") out = out "\010"
                        else if (e == "f") out = out "\014"
                        else if (e == "v") out = out "\013"
                        else if (e == "a") out = out "\007"
                        else if (e == "e") out = out "\033"
                        else if (e == "x" && i + 1 <= n) {
                            h1 = hexval(substr(v, i, 1)); h2 = hexval(substr(v, i + 1, 1))
                            if (h1 >= 0 && h2 >= 0) { out = out sprintf("%c", h1 * 16 + h2); i += 2 }
                            else out = out "x"
                        }
                        else out = out e
                    } else {
                        out = out ch; i++
                    }
                }
                v = out
            } else if (c == q) {
                # 单引号：内部两个单引号表示一个单引号，其余字面
                out = ""; i = 2; n = length(v)
                while (i <= n) {
                    ch = substr(v, i, 1)
                    if (ch == q) {
                        if (substr(v, i + 1, 1) == q) { out = out q; i += 2; continue }
                        break
                    }
                    out = out ch; i++
                }
                v = out
            } else {
                # 不带引号：去掉行尾的 " #注释"
                sub(/[[:space:]]+#.*$/, "", v)
                if (v ~ /^#/) v = ""
            }
            if (v != "") printf "%s", v
            exit
        }
    ' "$1" 2>/dev/null || true
}

# 注入面板密钥：已有非空 secret 时保留用户设置，重复执行不会重复插入。
# $2=需要沿用旧密钥时传入（如重装保留订阅），避免用户已保存的密钥失效。
ensure_controller_secret() { # $1=配置文件 $2=沿用旧密钥（可选），输出最终密钥
    local f="$1" reuse="${2:-}" cur new tmp q
    q=$'\x27'

    cur=$(read_controller_secret "$f")
    if [[ -n "$cur" ]]; then
        controller_secret="$cur"
        printf '%s' "$cur"
        return 0
    fi

    new="$reuse"
    if [[ -z "$new" ]]; then
        new=$(tr -dc 'A-Za-z0-9' </dev/urandom 2>/dev/null | head -c 24 || true)
        # 不设可猜的兜底（时间+进程号）：随机源不可用就失败，让调用方中止
        if (( ${#new} < 16 )); then
            log_error "随机密钥生成失败（/dev/urandom 不可用），已中止"
            return 1
        fi
    fi

    # 必须整体读入后再决定插入位置：secret 可能出现在 external-controller 之前，
    # 单趟流式处理会先命中 controller 分支而漏掉占位空值，导致出现重复 secret 键。
    tmp=$(mktemp "${ROOT_DIR}/.secret.XXXXXX")
    tmp_files+=("$tmp")
    # 写入前按 YAML 双引号规则转义：沿用的旧密钥可能含引号/反斜杠，
    # 直接拼接会写出非法 YAML，或让实际密钥与显示值不一致。
    MH_SECRET="$(escape_yaml_dq "$new")" awk -v q="$q" '
        BEGIN { s = ENVIRON["MH_SECRET"] }
        { lines[NR] = $0 }
        END {
            s_idx = 0; s_empty = 0; c_idx = 0
            for (i = 1; i <= NR; i++) {
                if (s_idx == 0 && lines[i] ~ /^secret:[[:space:]]*/) {
                    s_idx = i
                    v = lines[i]
                    sub(/^secret:[[:space:]]*/, "", v)
                    sub(/[[:space:]]+$/, "", v)
                    if (v == "" || v == "\"\"" || v == q q) s_empty = 1
                }
                if (c_idx == 0 && lines[i] ~ /^external-controller:/) c_idx = i
            }

            if (s_idx > 0 && !s_empty) {           # 已有有效密钥，原样输出
                for (i = 1; i <= NR; i++) print lines[i]
                exit
            }
            if (s_idx > 0) {                       # 替换 secret 占位空值
                for (i = 1; i <= NR; i++) {
                    if (i == s_idx) print "secret: \"" s "\""
                    else print lines[i]
                }
                exit
            }
            if (c_idx > 0) {                       # 插到 external-controller 之后
                for (i = 1; i <= NR; i++) {
                    print lines[i]
                    if (i == c_idx) print "secret: \"" s "\""
                }
                exit
            }
            for (i = 1; i <= NR; i++) print lines[i]
            print "secret: \"" s "\""
        }
    ' "$f" >"$tmp" || { log_error "写入面板密钥失败"; return 1; }

    mv -f -- "$tmp" "$f" || { log_error "写入面板密钥失败"; return 1; }
    controller_secret="$new"
    printf '%s' "$new"
}

# 解析配置里的 external-controller，输出「监听主机 端口」两段。
# 主机已剥离 IPv6 方括号；配置缺失时按默认 0.0.0.0:9090 处理。
controller_parts() {
    local addr host port

    addr=$(awk '
        /^[[:space:]]*external-controller:/ {
            sub(/^[[:space:]]*external-controller:[[:space:]]*/, "")
            sub(/[[:space:]]+$/, "")
            c = substr($0, 1, 1)
            if (c == "\"" || c == "\047") {
                # 带引号：只取引号内内容，行尾注释自然丢弃
                v = substr($0, 2)
                p = index(v, c)
                if (p > 0) v = substr(v, 1, p - 1)
                print v
            } else {
                # 不带引号：去掉行尾的 " #注释"，否则注释会被算进端口
                sub(/[[:space:]]+#.*$/, "")
                sub(/[[:space:]]+$/, "")
                print
            }
            exit
        }
    ' "$CONFIG_FILE" 2>/dev/null || true)

    port="9090"
    host="$addr"
    if [[ "$addr" == \[*\]:* ]]; then
        host="${addr#\[}"
        host="${host%%\]*}"
        port="${addr##*:}"
    elif [[ "$addr" == *:* ]]; then
        host="${addr%%:*}"
        port="${addr##*:}"
    fi

    printf '%s %s' "${host:-0.0.0.0}" "$port"
}

# 从配置读取面板监听地址，拼成可访问的 URL
# 监听 0.0.0.0 / :: 表示所有网卡，对外应显示本机 IPv4，而不是 0.0.0.0
panel_url() {
    local host port
    read -r host port <<<"$(controller_parts)"

    case "$host" in
        ""|0.0.0.0|"::")
            [[ -n "$ipv4" ]] || detect_network_info
            host="${ipv4:-127.0.0.1}"
            ;;
    esac

    # IPv6 主机在 URL 中必须带方括号，否则拼成 http://::1:9090/ui 打不开
    [[ "$host" == *:* ]] && host="[${host}]"
    printf 'http://%s:%s/ui' "$host" "$port"
}

# 抽取现有配置的 proxy-providers 段体（不含段头行），供重装时保留订阅。
# 只取段体：inject_providers 的标记分支会自行补 proxy-providers: 段头，
# 这里若带上段头会与它形成重复键，导致 YAML 解析失败。
extract_providers() { # $1=配置文件；无该段时输出为空
    awk -v re_pp="$RE_PROXY_PROVIDERS" '
        $0 ~ re_pp { f = 1; next }
        f && /^[^[:space:]#]/            { exit }
        f                               { print }
    ' "$1"
}

# 交互收集机场订阅并写入配置文件；重装时保留现有订阅，不再要求重新输入。
config_mihomo() {
    local bak idx=1 ans block="" block_file base merged keep=0 old_secret=""

    ask_secret

    bak=$(backup_config) || die "配置备份失败，已中止"
    [[ -n "$bak" ]] && log_success "原配置已备份：${bak}"

    # 覆盖安装时保留现有机场订阅，避免重装一次就要重输全部链接；
    # keep_existing=0 时跳过，按全新安装处理（不沿用旧订阅）
    if (( keep_existing )) && [[ -f "$CONFIG_FILE" ]]; then
        keep=$(count_providers "$CONFIG_FILE")
    fi

    log_info "开始下载默认配置文件..."
    base=$(mktemp "${ROOT_DIR}/.config.XXXXXX")
    tmp_files+=("$base")
    download_file "$CONFIG_URL" "$base" "默认配置" || die "配置文件下载失败"

    # 先校验上游配置本身：不通过就中止，现有配置保持不动
    if ! config_test "$base"; then
        log_error "上游默认配置未通过 mihomo 校验，已中止（现有配置未改动）"
        log_error "可自行准备配置文件放到 ${CONFIG_FILE} 后重启服务"
        return 1
    fi

    block_file=$(mktemp "${ROOT_DIR}/.block.XXXXXX")
    tmp_files+=("$block_file")

    # 保留安装时旧密钥一律沿用（无订阅也一样），不因没订阅就重新生成
    if (( keep_existing )) && [[ -f "$CONFIG_FILE" ]]; then
        old_secret=$(read_controller_secret "$CONFIG_FILE" 2>/dev/null || true)
    fi
    if (( keep > 0 )); then
        if ! extract_providers "$CONFIG_FILE" >"$block_file" || [[ ! -s "$block_file" ]]; then
            log_error "抽取现有订阅失败（现有配置未改动）"
            return 1
        fi
        log_success "已保留 ${keep} 个机场订阅"
    else
        while true; do
            block+=$(read_subscription "$idx")
            block+=$'\n'
            idx=$((idx + 1))
            read_input ans "${COLOR_CYAN}是否继续添加订阅？回车继续，输入 n/N 结束: ${COLOR_RESET}"
            [[ "$ans" =~ ^[nN]$ ]] && break
        done
        printf '%s' "$block" >"$block_file"
    fi

    merged=$(mktemp "${ROOT_DIR}/.config.XXXXXX")
    tmp_files+=("$merged")
    if ! inject_providers "$block_file" "$base" "$merged"; then
        log_error "订阅写入失败（现有配置未改动）"
        return 1
    fi

    # 面板密钥必须在校验前注入，避免把非法配置写进正式文件；
    # 未启用时不得调用注入函数，否则它会把空 secret 占位填上值
    if (( secret_enabled )); then
        ensure_controller_secret "$merged" "$old_secret" >/dev/null || return 1
    else
        controller_secret=""
    fi

    # 写入订阅后再校验一次，仍不通过则完全不落地
    if ! config_test "$merged"; then
        log_error "写入订阅后配置校验失败，已中止（现有配置未改动）"
        return 1
    fi

    mv -f -- "$merged" "$CONFIG_FILE"
    chmod 600 "$CONFIG_FILE" || log_warn "设置配置权限失败：${CONFIG_FILE}"

    apply_config "$bak" || return 1

    detect_network_info
    printf '\n'
    hr
    log_success "配置完成：${CONFIG_FILE}"
    log_success "mihomo 已启动并设置为开机自启"
    kv "面板地址" "${COLOR_GREEN}$(panel_url)${COLOR_RESET}"
    if [[ -n "$controller_secret" ]]; then
        kv "面板密钥" "${COLOR_GREEN}${controller_secret}${COLOR_RESET}"
        printf '%s\n' "${COLOR_YELLOW}面板已开启鉴权，首次访问需填写该密钥${COLOR_RESET}"
    else
        kv "面板密钥" "${COLOR_YELLOW}未启用（面板无鉴权）${COLOR_RESET}"
    fi
    printf '%s\n' "${COLOR_YELLOW}注意：mixed-port 7890 不受密钥保护，建议用防火墙限制来源${COLOR_RESET}"
    hr
}

# 跳过订阅时仍要落地一份可用配置：
# 否则 $CONFIG_FILE 从未创建，服务无法启动，"systemctl restart mihomo" 必然失败。
install_default_config_only() {
    local base bak old_secret=""
    ask_secret

    bak=$(backup_config) || { log_error "配置备份失败，已中止"; return 1; }
    [[ -n "$bak" ]] && log_success "原配置已备份：${bak}"

    # 沿用旧密钥：保留安装时此路径不保留订阅，但密钥没有必要每次重装都变；
    # 选不保留则按全新安装，不沿用
    if (( keep_existing )) && [[ -f "$CONFIG_FILE" ]]; then
        old_secret=$(read_controller_secret "$CONFIG_FILE")
    fi

    log_info "正在下载默认配置文件..."
    base=$(mktemp "${ROOT_DIR}/.config.XXXXXX")
    tmp_files+=("$base")
    if ! download_file "$CONFIG_URL" "$base" "默认配置"; then
        log_error "默认配置下载失败"
        return 1
    fi

    # 未启用密钥时不得调用注入函数，否则它会把空 secret 占位填上值
    if (( secret_enabled )); then
        ensure_controller_secret "$base" "$old_secret" >/dev/null || return 1
    else
        controller_secret=""
    fi

    if ! config_test "$base"; then
        log_error "默认配置未通过 mihomo 校验"
        return 1
    fi

    mv -f -- "$base" "$CONFIG_FILE"
    chmod 600 "$CONFIG_FILE" || log_warn "设置配置权限失败：${CONFIG_FILE}"

    if [[ "$init_sys" == "unknown" ]]; then
        log_warn "未识别 init 系统，跳过服务启动"
        log_warn "请手动启动：${BIN_FILE} -d ${ROOT_DIR}"
        return 0
    fi

    if ! service_do restart; then
        log_error "服务启动失败，请查看日志：$(log_view_cmd)"
        return 1
    fi
    if ! wait_active 10; then
        log_error "服务未处于运行状态，请查看日志：$(log_view_cmd)"
        return 1
    fi

    detect_network_info
    printf '\n'
    hr
    log_success "已使用默认配置启动（尚未添加机场订阅）"
    kv "面板地址" "${COLOR_GREEN}$(panel_url)${COLOR_RESET}"
    if [[ -n "$controller_secret" ]]; then
        kv "面板密钥" "${COLOR_GREEN}${controller_secret}${COLOR_RESET}"
    else
        kv "面板密钥" "${COLOR_YELLOW}未启用（面板无鉴权）${COLOR_RESET}"
    fi
    kv "下一步" "执行 ${COLOR_GREEN}mihomo${COLOR_RESET} → 配置管理 → 添加机场订阅"
    hr
    return 0
}

# 准备安装目录，覆盖安装前确认是否继续、是否保留现有订阅与配置。
prepare_dirs() {
    if [[ -d "$ROOT_DIR" ]]; then
        log_warn "检测到已存在的安装目录：${ROOT_DIR}"
        local bak ans=""
        if ! is_interactive; then
            log_info "非交互环境，继续覆盖安装（现有机场订阅将保留，配置会先备份）"
        else
            read_input ans "${COLOR_CYAN}继续将覆盖安装，是否继续？(y/N): ${COLOR_RESET}"
            case "$ans" in
                [Yy]*) ;;
                *) log_info "已取消安装"; exit 0 ;;
            esac

            read_input ans "${COLOR_CYAN}是否保留现有订阅与配置（保留会先备份，不保留将直接覆盖）？(Y/n): ${COLOR_RESET}"
            case "$ans" in
                [Nn]*) keep_existing=0 ;;
                *)     keep_existing=1 ;;
            esac
        fi

        if (( keep_existing )); then
            bak=$(backup_config) || die "配置备份失败，已中止安装"
            [[ -n "$bak" ]] && log_success "原配置已备份：${bak}"
        else
            log_warn "不保留现有配置：将直接覆盖，不生成 .bak 备份"
        fi

        # 不在此处停服务、删二进制：下载与校验全部在旧内核运行时完成，
        # 真正的替换由 install_binary 负责（自带备份与失败回滚）。
        # 否则下载失败会把机器留在"无内核"状态。
    fi
    mkdir -p "$ROOT_DIR"
    cd "$ROOT_DIR" || die "无法进入 ${ROOT_DIR}"
}

# 安装主流程：环境检测 → 依赖 → 内核 → 服务 → 面板 → 配置。
install_mihomo() {
    step "检测系统环境"
    detect_distro
    require_downloader
    log_info "系统: ${distro}    包管理器: ${pkg_mgr}    init: ${init_sys}"

    step "检测网络连通性"
    check_network

    step "安装运行依赖"
    install_dependencies

    step "检查 IP 转发"
    check_ip_forward

    step "检测系统架构"
    detect_arch
    log_info "架构：${arch_raw} → ${arch}"

    step "下载 mihomo 内核"
    prepare_dirs
    download_mihomo_binary || die "mihomo 安装失败"

    step "安装系统服务"
    install_service || die "系统服务安装失败"

    step "安装管理面板"
    install_webui || log_warn "管理面板安装失败，不影响内核运行"

    step "安装管理脚本"
    install_manager || die "管理脚本安装失败"

    step "写入配置"
    if (( keep_existing )) && (( $(count_providers "$CONFIG_FILE" 2>/dev/null || printf '0') > 0 )); then
        log_info "检测到已有机场订阅，将保留并刷新默认配置"
        config_mihomo || die "配置写入失败，请检查上方错误输出"
    else
        printf '%s\n' "${COLOR_GREEN}y${COLOR_RESET}  下载默认配置并添加机场订阅"
        printf '%s\n' "${COLOR_GREEN}n${COLOR_RESET}  仅安装默认配置，稍后再添加订阅"

        local ans="y"
        if is_interactive; then
            read_input ans "请选择 [y/n，默认 y]: "
        else
            # 非交互（管道 / 无 TTY）无法输入订阅链接：默认只装默认配置，
            # 否则 read 遇 EOF 会让 read_input 直接 exit 130，把安装留在"有内核无配置"状态。
            ans="n"
            log_info "非交互环境，仅安装默认配置（订阅请在安装后用 mihomo 菜单 10 添加）"
        fi
        ans=${ans:-y}
        case "$ans" in
            [Yy]*)
                config_mihomo || die "配置写入失败，请检查上方错误输出"
                ;;
            *)
                log_warn "已跳过订阅配置，仅安装默认配置"
                if ! install_default_config_only; then
                    log_error "默认配置安装失败，安装未完成（安装器已保留，可修复后重试）"
                    log_info "也可以手动准备配置放到 ${CONFIG_FILE}，再执行 mihomo 菜单 6 重启服务"
                    return 1
                fi
                ;;
        esac
    fi

    printf '\n'
    hr
    log_success "安装完成"
    kv "安装目录" "$ROOT_DIR"
    kv "面板地址" "${COLOR_GREEN}$(panel_url)${COLOR_RESET}"
    if [[ -n "$controller_secret" ]]; then
        kv "面板密钥" "${COLOR_GREEN}${controller_secret}${COLOR_RESET}"
    else
        kv "面板密钥" "${COLOR_YELLOW}未启用（面板无鉴权）${COLOR_RESET}"
    fi
    hr
    printf '%s\n' "${COLOR_CYAN}后续操作${COLOR_RESET}"
    cmd_row "mihomo"  "进入交互管理菜单（安装、更新、卸载、配置）"
    hr

    # 只在成功横幅打印完之后删除自身：失败路径要保留脚本以便重试，
    # 且不能靠退出码判定——取消安装 / --help / Ctrl+D 也都是 exit 0
    remove_installer
}

# 输出命令行帮助。
usage() {
    cat <<EOF
mihomo 一键安装脚本 v${SCRIPT_VERSION}

脚本与配套文件固定从 GitHub main 分支获取，不提供其他脚本通道。

安装方式：

  bash <(curl -fsSL ${REPO_URL}/main/install.sh)

  也可以先下载再执行（curl / wget 有其一即可）：
    curl -fsSL -o install.sh ${REPO_URL}/main/install.sh
    bash install.sh

  国内网络慢可换 jsDelivr CDN：
    curl -fsSL -o install.sh https://cdn.jsdelivr.net/gh/${SHELL_REPO}@main/install.sh && bash install.sh

  安装成功后会删除本次运行的 install.sh（源码目录内运行、或管道执行时不会删）。

用法: bash install.sh [选项]

选项:
  -h, --help           显示帮助
  -v, --version        显示版本
  --channel stable     安装正式版内核（stable）
  --channel alpha      安装测试版内核（alpha）

说明:
  脚本与配套文件固定取自 main 分支；--channel 决定安装哪个 mihomo 内核版本，
  两者互不影响。
  未指定 --channel 时：全新安装默认正式版内核（stable），覆盖安装沿用
  当前内核通道；交互安装会先询问并以该默认值为准，非交互直接取默认值。
  安装成功后自动删除本次运行的 install.sh，避免残留；安装失败时保留以便重试。
  支持 apt / dnf(yum) / pacman / apk / zypper 系发行版：
    Debian、Ubuntu 及其衍生版（Mint、Kali、Armbian 等）
    Fedora、RHEL、CentOS、Rocky、AlmaLinux、Amazon Linux
    Arch、Manjaro、EndeavourOS
    Alpine
    openSUSE / SLES
  其余发行版将跳过依赖安装，工具齐全时仍可继续。
  支持架构：x86_64 i686 aarch64 armv7l s390x
  需 root 权限。
  安装目录 ${ROOT_DIR}
EOF
}

# 解析命令行参数。
parse_args() {
    while (( $# )); do
        case "$1" in
            -h|--help)    usage; exit 0 ;;
            -v|--version) printf 'install.sh v%s\n' "$SCRIPT_VERSION"; exit 0 ;;
            --channel)
                [[ -n "${2:-}" ]] || die "--channel 缺少参数（stable / alpha）"
                channel="$2"
                shift 2
                ;;
            --channel=*)
                channel="${1#*=}"
                # 空值与缺参同样处理：静默当成"未指定"会让人以为参数生效了
                [[ -n "$channel" ]] || die "--channel 缺少参数（stable / alpha）"
                shift
                ;;
            -*)
                log_error "未知参数：$1"
                usage
                # 参数错误统一使用退出码 2，与通用错误（1）区分。
                exit 2
                ;;
            *)
                log_error "不支持位置参数：$1（脚本固定从 main 分支安装）"
                usage
                exit 2
                ;;
        esac
    done

    case "$channel" in
        ""|stable|alpha) ;;
        *) die "无效的内核通道：${channel}（可选 stable / alpha）" ;;
    esac
}

# 未通过 --channel 指定且处于交互终端时，询问安装通道。
choose_channel() {
    [[ -n "$channel" ]] && return 0

    # 覆盖安装时默认沿用当前内核通道，避免测试版被悄悄换回正式版
    local default_channel="stable" current_version=""
    if [[ -f "$VERSION_FILE" ]]; then
        current_version=$(cat "$VERSION_FILE" 2>/dev/null || true)
        [[ "$current_version" == *alpha* ]] && default_channel="alpha"
    fi

    if ! is_interactive; then
        channel="$default_channel"
        return 0
    fi

    printf '\n'
    hr
    printf '%s\n' "${COLOR_CYAN}请选择要安装的内核通道${COLOR_RESET}"
    local stable_note="" alpha_note="" default_choice="1"
    if [[ "$default_channel" == "alpha" ]]; then
        alpha_note="（默认，当前已安装）"; default_choice="2"
    else
        stable_note="（默认）"
    fi
    printf '%s\n' "${COLOR_GREEN}1${COLOR_RESET}. 正式版 stable${stable_note}"
    printf '%s\n' "${COLOR_GREEN}2${COLOR_RESET}. 测试版 alpha${alpha_note}"
    hr

    local answer=""
    read_input answer "请输入选项 [${default_choice}]: "
    answer=${answer//[[:space:]]/}
    case "$answer" in
        2|a|A|alpha|Alpha)   channel="alpha" ;;
        1|s|S|stable|Stable) channel="stable" ;;
        *)                   channel="$default_channel" ;;
    esac
    # channel_name 已包含中文名与英文代号（如「正式版（stable）」），此处不再重复拼接通道值
    log_info "已选择：$(channel_name "$channel")"
}

# 脚本入口。
main() {
    # 颜色必须在任何日志、菜单和分隔线输出之前完成初始化。
    setup_colors
    parse_args "$@"
    acquire_lock
    resolve_self_path     # 必须在任何 cd 之前解析 $0，供安装成功后自删除使用
    print_script_header

    log_info "脚本来源：GitHub main 分支"

    choose_channel        # 未指定 --channel 时交互询问，默认正式版
    install_mihomo
}

main "$@"
