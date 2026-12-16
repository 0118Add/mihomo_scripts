#!/usr/bin/env bash

# --------------------------------------------------
# name   : mihomo.sh
# desc   : mihomo 内核与订阅配置的交互式管理脚本
# date   : 2026-12-16 19:15:32
# author : ChatGPT JK789
# ver    : 2.6.23
# --------------------------------------------------

# 与 install.sh 共用同名函数，改动同步两份；脚本固定取 main，内核通道独立

# 必须用 bash 运行（守卫在 set 之前，用单括号）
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
readonly SCRIPT_VERSION="2.6.23"

# 收紧新建文件的默认权限：配置与临时文件只允许属主访问。
umask 077

# 脚本元数据：页头显示的名称、作者与使用说明统一从这里取值。
readonly SCRIPT_NAME="mihomo 管理脚本"
readonly SCRIPT_AUTHOR="ChatGPT JK789"
readonly USAGE_NOTE_1="更新内核不影响配置；覆盖安装会保留订阅与面板密钥"
readonly USAGE_NOTE_2="添加订阅请用「配置管理」，勿直接编辑配置文件"

readonly ROOT_DIR="/root/mihomo"
readonly CONFIG_FILE="${ROOT_DIR}/config.yaml"
readonly BIN_FILE="${ROOT_DIR}/mihomo"
readonly VERSION_FILE="${ROOT_DIR}/version.txt"
readonly SHELL_FILE="/usr/bin/mihomo"
readonly SERVICE_SYSTEMD="/etc/systemd/system/mihomo.service"
readonly SERVICE_OPENRC="/etc/init.d/mihomo"
readonly SYSCTL_FILE="/etc/sysctl.d/99-mihomo-forward.conf"
readonly SYSCTL_FILE_LEGACY="/etc/sysctl.d/99-ip-forward.conf"
# 不写日志文件；旧日志路径仅供卸载清理
readonly LEGACY_LOG_FILE="/var/log/mihomo.log"
readonly LEGACY_INSTALL_LOG="/var/log/mihomo-install.log"
readonly LOGCLEAN_SERVICE="/etc/systemd/system/mihomo-logclean.service"
readonly LOGCLEAN_TIMER="/etc/systemd/system/mihomo-logclean.timer"
readonly LOGCLEAN_PERIODIC="/etc/periodic/daily/mihomo-logclean"

# 仓库地址与脚本发布通道：脚本与配套文件固定取自 main 分支。
readonly REPO_URL="https://raw.githubusercontent.com/Abcd789JK/mihomo_scripts"
readonly SHELL_REPO="Abcd789JK/mihomo_scripts"
readonly REPO_RAW="${REPO_URL}/main"
readonly CONFIG_URL="${REPO_RAW}/config.yaml"
readonly SHELL_URL="${REPO_RAW}/mihomo.sh"
readonly INSTALL_URL="${REPO_RAW}/install.sh"
readonly MIHOMO_RELEASE="https://github.com/MetaCubeX/mihomo/releases/download"
readonly MIHOMO_VERSION_URL="${MIHOMO_RELEASE}/Prerelease-Alpha/version.txt"
readonly MIHOMO_API="https://api.github.com/repos/MetaCubeX/mihomo/releases/latest"
readonly MIHOMO_API_TAGS="https://api.github.com/repos/MetaCubeX/mihomo/releases/tags"
# proxy-providers 段头正则唯一定义，改判定只改这里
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
channel=""             # stable=正式版内核 / alpha=测试版内核
ipv4=""
ipv6=""
use_cdn=false
url_prefix=""          # 空 = 直连；非空 = 已验证可用的镜像前缀
resolved_url=""        # resolve_url 的结果（全局返回，避免子 shell 丢失选源结论）
race_winner=-1         # race_probe 胜出候选下标
source_decided=0       # 1=本轮已测速/下载验证选源，后续下载不再重复探测
source_decided_at=-600 # 选源结论时刻（SECONDS），超过 10 分钟重新探测，避免网络变化后用旧结论
network_info_at=-60    # detect_network_info 上次执行时刻（SECONDS），10 秒内复用
controller_secret=""   # 面板密钥，重置配置时重新生成
secret_enabled=1       # 是否启用面板密钥：1=启用 0=禁用（由 ask_secret 决定）
provider_total=0       # select_provider 统计到的订阅总数
provider_num=""        # select_provider 选中的订阅编号
provider_target=""     # select_provider 选中的 provider 键名（如 provider_02:）
tmp_files=()
lock_held_dir=""       # 本进程创建（或 exec 接管）的目录锁路径，cleanup 时删除；借用父进程锁时为空

# 颜色常量默认空，setup_colors 初始化
COLOR_RESET=''
COLOR_RED=''
COLOR_GREEN=''
COLOR_YELLOW=''
COLOR_BLUE=''
COLOR_CYAN=''
COLOR_BRIGHT_CYAN=''
COLOR_GRAY=''

# 按终端与 NO_COLOR 初始化颜色
setup_colors() {
    if [[ -t 1 && -t 2 && -z "${NO_COLOR+x}" && -n "${TERM:-}" && "$TERM" != 'dumb' ]]; then
        COLOR_RESET=$'\033[0m'
        COLOR_RED=$'\033[31m'
        COLOR_GREEN=$'\033[32m'
        COLOR_YELLOW=$'\033[33m'
        COLOR_BLUE=$'\033[34m'
        COLOR_CYAN=$'\033[36m'
        COLOR_BRIGHT_CYAN=$'\033[96m'
        COLOR_GRAY=$'\033[90m'
    fi
}

# 日志只输出 stderr，不落盘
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

# 输出错误并退出（仅入口层）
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

# 清理登记的临时文件与自持目录锁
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

# 运行锁：单实例，锁在 /run/mihomo-scripts，flock 不可用退化目录锁
# 借用父锁不删除，exec 接管负责删除，假锁不认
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
        # 目录锁继承：exec 接管负责删，子安装器借用不删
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
        # 子 shell 试开锁文件，追加打开不截断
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
        # 残留锁清理重试，占用不抢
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

# 是否交互终端，管道场景取默认值
is_interactive() { [[ -t 0 ]]; }

# 原子替换文件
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

# YAML 双引号完整转义（密钥用）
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

# 交互确认，只有 y/yes 为是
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

# 发行版识别，未识别降级不装依赖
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
            # 关锁描述符 9 防 supervisor 占锁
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

# 轮询等服务运行，连续 10 次才算稳定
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

# 判断是否已启用开机自启。
service_is_enabled() {
    local out=""
    case "$init_sys" in
        systemd)
            systemctl is-enabled --quiet mihomo 2>/dev/null
            ;;
        openrc)
            out=$(rc-status default 2>/dev/null || true)
            [[ "$out" == *mihomo* ]]
            ;;
        *)
            return 1
            ;;
    esac
}

# curl 优先，无则 wget；不自动装依赖

# 取回内容写到标准输出：$1=URL $2=连接超时 $3=总超时。
http_get() {
    if command_exists curl; then
        curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout "$2" --max-time "$3" "$1" 2>/dev/null
    else
        wget -qO- --timeout="$3" -t 1 "$1" 2>/dev/null
    fi
}

# 下载到文件：$1=URL $2=输出文件 $3=总超时。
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

# 探测可达性，不用 HEAD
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

# 读重定向目标（版本号兜底）
http_redirect() { # $1=URL $2=总超时
    if command_exists curl; then
        curl -sSI --proto '=https' --proto-redir '=https' -o /dev/null -w '%{redirect_url}' \
            --connect-timeout 8 --max-time "$2" "$1" 2>/dev/null || true
    else
        local loc
        # wget 跟随跳转取第一条 Location
        loc=$(wget --server-response --spider --timeout="$2" -t 1 "$1" 2>&1 \
                | sed -n 's/^[[:space:]]*[Ll]ocation: *//p' | head -n 1 | tr -d '\r' || true)
        printf '%s' "${loc%%[[:space:]]*}"
    fi
}

# 探测地址是否可达（小文件用）
probe_url() {
    http_probe "$1" 8
}

# 终止后台探测及子进程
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

# 并行竞速探测，首个成功胜出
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

# 探测直连，三目标竞速
check_network() {
    # 重新探测清旧选源结论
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

# 地址解析竞速，结果写 resolved_url；大资产传 probe_asset
resolve_url() { # $1=url $2=探测函数 $3=排除的源前缀（重试时传刚失败的源），结果写入全局 resolved_url
    local url="$1" probe="${2:-probe_url}" exclude="${3:-}" m
    local -a cands=() prefixes=() ordered=()
    resolved_url=""
    # 复用选源结论，失败换源更新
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

# 实测下载速度 KB/s
measure_speed() { # $1=url
    local url="$1" res got
    if command_exists curl; then
        res=$(curl -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 4 --max-time 4 --range 0-1048575 \
                  -o /dev/null -w '%{size_download} %{time_total} %{time_starttransfer}' "$url" 2>/dev/null || true)
        [[ -n "$res" ]] || { printf '0'; return 0; }
        # 只算传输耗时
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

# 按速度选源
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

    # 镜像逐个测速（并行分摊带宽不公平）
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
    # 超时分档：小文件 120 秒，大资产放宽
    (( max > 5242880 )) && timeout=900
    http_download "$url" "$out" "$timeout" "$max" || return 1
    [[ -s "$out" ]]
}

# 下载内容校验：非空、不超上限、非 HTML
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

# 统一下载，校验通过才 mv，失败换源；大资产传 probe_asset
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

    # 首选源失败依次换备用源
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

# HEAD 探测资产存在，不拉响应体
probe_asset() {
    local url="$1"
    http_head "$url" 6 && return 0
    # 部分镜像不支持 HEAD，退回范围请求兜底
    [[ "$(http_range_size "$url" 1 8)" != "0" ]]
}

# 内核资产并行竞速探测
asset_exists() { # $1=url
    local -a cands=("$1")
    local m
    for m in "${MIRRORS[@]}"; do
        cands+=("${m}/$1")
    done
    race_probe probe_asset "${cands[@]}"
}

# 架构识别，amd64 用 compatible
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

# 版本号只校验文件名安全
valid_version() {
    local v="$1"
    [[ -n "$v" && ${#v} -le 64 ]] || return 1
    grep -Eq '^[0-9A-Za-z][0-9A-Za-z._-]*$' <<<"$v"
}

# 内核通道判定：alpha-<哈希> 为测试版，纯数字为正式版。
detect_channel() { # $1=版本号
    case "$1" in
        *alpha*) printf 'alpha' ;;
        *)       printf 'stable' ;;
    esac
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

# 正式版版本号，API 优先、302 兜底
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

# 正式版 SHA256 取 API asset.digest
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

# 完整性校验，取不到降级告警不阻断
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
            # 校验取不到换源重试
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

# 本机对外 IPv4/IPv6，跳过 TUN/容器网卡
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

    ipv6=""
    while read -r iface cidr; do
        [[ -n "$iface" && -n "$cidr" ]] || continue
        case "$iface" in
            lo|lo:*|Meta|meta|tun*|utun*|tap*|wg*|docker*|veth*|br-*|virbr*|cni*|flannel*)
                continue
                ;;
        esac
        ipv6="${cidr%%/*}"
        break
    done < <(ip -o -6 addr show scope global 2>/dev/null | awk '{print $2, $4}')
    network_info_at="$SECONDS"
}

# 校验 mihomo 是否已安装。
check_installation() {
    if [[ ! -f "$BIN_FILE" ]]; then
        log_error "未检测到 mihomo，请先执行安装"
        return 1
    fi
    return 0
}

# 打印状态面板，按系统运行 / 版本更新 / 网络访问三组排列，不新增分组标题。
show_status() {
    local install_status run_status auto_start software_version update_time script_path
    local kernel_chan
    detect_network_info

    script_path=$(command -v mihomo 2>/dev/null || true)
    [[ -n "$script_path" ]] || script_path="$SHELL_FILE"

    # 更新日期取文件头 date
    update_time=""
    if [[ -f "$script_path" ]]; then
        update_time=$(awk '/^#[[:space:]]*date[[:space:]]*:/ {
            sub(/^#[[:space:]]*date[[:space:]]*:[[:space:]]*/, "")
            print
            exit
        }' "$script_path" 2>/dev/null || true)
        update_time=${update_time%"${update_time##*[![:space:]]}"}
    fi
    [[ -n "$update_time" ]] || update_time="未知"

    if [[ ! -f "$BIN_FILE" ]]; then
        install_status="${COLOR_GRAY}未安装${COLOR_RESET}"
        run_status="${COLOR_GRAY}未安装${COLOR_RESET}"
        auto_start="${COLOR_GRAY}未安装${COLOR_RESET}"
        software_version="${COLOR_GRAY}未安装${COLOR_RESET}"
        kernel_chan="未安装"
    else
        install_status="${COLOR_GREEN}已安装${COLOR_RESET}"
        # 正常停止用灰色"已停止"，只有 systemd 明确报 failed 才算运行异常。
        case "$init_sys" in
            systemd)
                local run_out
                run_out=$(systemctl is-active mihomo 2>/dev/null || true)
                if [[ "$run_out" == "active" ]]; then
                    run_status="${COLOR_GREEN}运行中${COLOR_RESET}"
                elif [[ "$run_out" == "failed" ]]; then
                    run_status="${COLOR_RED}异常${COLOR_RESET}"
                else
                    run_status="${COLOR_GRAY}已停止${COLOR_RESET}"
                fi
                ;;
            openrc)
                if service_is_active; then
                    run_status="${COLOR_GREEN}运行中${COLOR_RESET}"
                else
                    run_status="${COLOR_GRAY}已停止${COLOR_RESET}"
                fi
                ;;
            *)
                run_status="${COLOR_GRAY}未知${COLOR_RESET}"
                ;;
        esac
        case "$init_sys" in
            systemd|openrc)
                if service_is_enabled; then
                    auto_start="${COLOR_GREEN}已启用${COLOR_RESET}"
                else
                    auto_start="${COLOR_GRAY}已禁用${COLOR_RESET}"
                fi
                ;;
            *)
                auto_start="${COLOR_GRAY}未知${COLOR_RESET}"
                ;;
        esac
        if [[ -f "$VERSION_FILE" ]]; then
            software_version=$(cat "$VERSION_FILE" 2>/dev/null || true)
            [[ -n "$software_version" ]] || software_version="未知"
        else
            software_version="未知"
        fi
        if [[ "$software_version" != "未知" ]]; then
            kernel_chan=$(channel_name "$(detect_channel "$software_version")")
        else
            kernel_chan="未知"
        fi
    fi

    # 系统运行
    kv "安装状态" "$install_status"
    kv "运行状态" "$run_status"
    kv "开机自启" "$auto_start"
    if [[ "$distro" == "Unknown" || -z "$distro" ]]; then
        kv "当前系统" "${COLOR_GRAY}未知${COLOR_RESET}"
    else
        kv "当前系统" "$distro"
    fi
    hr

    # 版本更新：内核通道按内核版本真实信息着色；脚本固定 main，不单独展示通道。
    kv "内核版本" "$software_version"
    if [[ -f "$BIN_FILE" && "$software_version" != "未安装" && "$software_version" != "未知" ]]; then
        if [[ "$(detect_channel "$software_version")" == "alpha" ]]; then
            kv "内核通道" "${COLOR_YELLOW}${kernel_chan}${COLOR_RESET}"
        else
            kv "内核通道" "${COLOR_GREEN}${kernel_chan}${COLOR_RESET}"
        fi
    else
        kv "内核通道" "${COLOR_GRAY}${kernel_chan}${COLOR_RESET}"
    fi
    # 脚本版本不在此展示：菜单页头（print_header）已显示一次。
    kv "脚本更新时间" "$update_time"
    hr

    # 网络访问
    if [[ -n "$ipv4" ]]; then
        kv "本机IPv4" "$ipv4"
    else
        kv "本机IPv4" "${COLOR_GRAY}无${COLOR_RESET}"
    fi
    if [[ -n "${ipv6:-}" ]]; then
        kv "本机IPv6" "$ipv6"
    else
        kv "本机IPv6" "${COLOR_GRAY}无${COLOR_RESET}"
    fi
    if [[ -f "$CONFIG_FILE" ]]; then
        # 面板地址标签仍为青色（kv 统一），URL 本身用亮青色以便阅读；正常字重，不加粗、不加下划线
        kv "面板地址" "${COLOR_BRIGHT_CYAN}$(panel_url)${COLOR_RESET}"
    else
        kv "面板地址" "${COLOR_GRAY}未安装${COLOR_RESET}"
    fi
}

# 执行服务操作并打印结果。
service_action() { # $1=start|stop|restart|enable|disable
    local action="$1" text
    case "$action" in
        start)   text="启动"         ;;
        stop)    text="停止"         ;;
        restart) text="重启"         ;;
        enable)  text="启用开机自启" ;;
        disable) text="禁用开机自启" ;;
        *) log_error "未知操作：${action}"; return 1 ;;
    esac

    check_installation || return 1

    if [[ "$action" == "enable" || "$action" == "disable" ]]; then
        if [[ "$action" == "enable" ]] && service_is_enabled; then
            log_warn "已${text}，无需重复操作"
            return 0
        fi
        if [[ "$action" == "disable" ]] && ! service_is_enabled; then
            log_warn "已${text}，无需重复操作"
            return 0
        fi
        log_info "正在${text}，请等待..."
        if service_enable_toggle "$action"; then
            log_success "${text}成功"
            return 0
        fi
        log_error "${text}失败"
        return 1
    fi

    if [[ "$action" == "start" ]] && service_is_active; then
        log_warn "已${text}，无需重复操作"
        return 0
    fi
    if [[ "$action" == "stop" ]] && ! service_is_active; then
        log_warn "已${text}，无需重复操作"
        return 0
    fi

    log_info "正在${text}，请等待..."
    # 直接判断命令返回码，不再依赖 $?（set -e 下不可达）
    if ! service_do "$action"; then
        log_error "${text}失败"
        return 1
    fi
    if [[ "$action" == "stop" ]]; then
        if service_is_active; then
            log_error "${text}失败：进程仍在运行"
            return 1
        fi
        log_success "${text}成功"
        return 0
    fi
    if wait_active 10; then
        log_success "${text}成功"
    else
        log_error "${text}失败，请查看日志：$(log_view_cmd)"
        return 1
    fi
}

# 按 init 系统给出统一的日志查看命令，供启动失败提示复用。
log_view_cmd() {
    case "$init_sys" in
        openrc) printf '%s' 'logread | grep -i mihomo' ;;
        *)      printf '%s' 'journalctl -u mihomo -n 50' ;;
    esac
}

# 面板鉴权由用户决定是否启用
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

# 未启用密钥警告（三处共用）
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

# 移除配置中的 secret 行，用于禁用与重新生成。
strip_controller_secret() { # $1=配置文件
    local f="$1" tmp
    [[ -f "$f" ]] || return 1
    tmp=$(mktemp "${ROOT_DIR}/.secret.XXXXXX")
    tmp_files+=("$tmp")
    awk '!/^secret:/' "$f" >"$tmp" || return 1
    mv -f -- "$tmp" "$f" || return 1
    controller_secret=""
}

# 读面板密钥，按 YAML 引号还原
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

# 注入密钥，已有非空保留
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

    # 整体读入再定插入位置防重复 secret
    tmp=$(mktemp "${ROOT_DIR}/.secret.XXXXXX")
    tmp_files+=("$tmp")
    # 写前转义密钥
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

# 解析 external-controller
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

# 面板监听地址拼 URL，0.0.0.0 显示本机 IPv4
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

# 备份当前配置，固定覆盖同一份 .bak，不累积时间戳文件。
backup_config() {
    local bak="${CONFIG_FILE}.bak"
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

# 计算下一个可用的订阅编号。
next_provider_index() {
    local max
    max=$(awk -v re_pp="$RE_PROXY_PROVIDERS" '
        $0 ~ re_pp { f = 1; next }
        f && /^[^[:space:]#]/            { f = 0 }
        f && /^[[:space:]]+provider_[0-9]+:/ {
            v = $1
            sub(/^provider_/, "", v)
            sub(/:.*$/, "", v)
            if (v + 0 > max) max = v + 0
        }
        END { print max + 0 }
    ' "$CONFIG_FILE")
    printf '%d' "$((max + 1))"
}

# 列出订阅，含无 additional-prefix 的条目，缩进不限
list_providers() {
    awk -v re_pp="$RE_PROXY_PROVIDERS" '
        function show() {
            if (cur != "") {
                printf "%s  %s\n", cur, (pname == "" ? "<未命名>" : pname)
                cur = ""
                pname = ""
            }
        }
        $0 ~ re_pp { f = 1; next }
        f && /^[^[:space:]#]/            { show(); f = 0 }
        f && /^[[:space:]]+provider_[0-9]+:/ {
            show()
            cur = $1
            sub(/^provider_/, "", cur)
            sub(/:$/, "", cur)
            next
        }
        f && cur != "" && /additional-prefix:/ {
            v = $0
            sub(/.*additional-prefix:[[:space:]]*/, "", v)
            gsub(/[]["]/, "", v)
            pname = v
            next
        }
        END { show() }
    ' "$CONFIG_FILE"
}

# 按编号取 provider 键，编号不存在输出空
provider_key() { # $1=编号
    awk -v re_pp="$RE_PROXY_PROVIDERS" -v n="$1" '
        $0 ~ re_pp { f = 1; next }
        f && /^[^[:space:]#]/            { f = 0 }
        f && /^[[:space:]]+provider_[0-9]+:/ {
            k = $1
            v = k
            sub(/^provider_/, "", v)
            sub(/:$/, "", v)
            if (v + 0 == n + 0) { print k; exit }
        }
    ' "$CONFIG_FILE"
}

# 段外有编号引用时不可重编号
has_provider_refs() { # $1=文件
    awk -v re_pp="$RE_PROXY_PROVIDERS" '
        $0 ~ re_pp { in_pp = 1; next }
        in_pp && /^[^[:space:]#]/ { in_pp = 0 }
        !in_pp && /provider_[0-9]/ { found = 1 }
        END { exit(found ? 0 : 1) }
    ' "$1"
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

# 回滚配置，失败给手动恢复命令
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

    # init 未知只保证配置有效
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

# 校验通过才原子替换配置并重启
commit_config() { # $1=新文件 $2=备份路径 $3=描述
    local new="$1" bak="$2" desc="$3"
    if ! config_test "$new"; then
        log_error "${desc}失败：新配置未通过校验，现有配置未改动"
        return 1
    fi
    if ! atomic_install "$new" "$CONFIG_FILE" 600; then
        log_error "${desc}失败：无法写入配置"
        return 1
    fi
    if ! apply_config "$bak"; then
        log_error "${desc}失败"
        return 1
    fi
    log_success "${desc}完成"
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

# 写 provider 块，带数量校验；传文件路径不用 stdin
inject_providers() { # $1=块文件 $2=源配置 $3=输出文件
    local block_file="$1" src="$2" dst="$3" before after dup

    if [[ ! -s "$block_file" ]]; then
        log_error "没有可写入的订阅内容"
        return 1
    fi

    before=$(count_providers "$src")

    if grep -Eq "$RE_PROXY_PROVIDERS" "$src"; then
        # 追加段末并重排缩进、去空行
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

# 交互新增一个或多个机场订阅。
add_provider() {
    check_installation || return 1
    if [[ ! -f "$CONFIG_FILE" ]]; then
        log_error "配置文件不存在：${CONFIG_FILE}"
        return 1
    fi

    local bak block_file tmp idx ans block="" before
    bak=$(backup_config) || return 1
    before=$(count_providers)
    idx=$(next_provider_index)
    log_info "当前共有 ${before} 个订阅，新增编号从 $(printf '%02d' "$idx") 开始"

    while true; do
        block+=$(read_subscription "$idx")
        block+=$'\n'
        idx=$((idx + 1))
        read_input ans "${COLOR_CYAN}是否继续添加？回车继续，输入 n/N 结束: ${COLOR_RESET}"
        [[ "$ans" =~ ^[nN]$ ]] && break
    done

    block_file=$(mktemp "${ROOT_DIR}/.block.XXXXXX")
    tmp_files+=("$block_file")
    printf '%s' "$block" >"$block_file"

    tmp=$(mktemp "${ROOT_DIR}/.config.XXXXXX")
    tmp_files+=("$tmp")
    # inject_providers 内部已做空块校验、段存在校验与数量校验
    if ! inject_providers "$block_file" "$CONFIG_FILE" "$tmp"; then
        log_error "新增订阅失败，现有配置未改动"
        return 1
    fi

    commit_config "$tmp" "$bak" "新增订阅"
}

# 交互修改指定订阅的链接与名称。
modify_provider() {
    check_installation || return 1

    # 选号在前、备份在后：订阅为空时 select_provider 直接返回，不产生无用备份
    select_provider "修改" || return 1
    local bak url name tmp target="$provider_target"
    bak=$(backup_config) || return 1

    while true; do
        read_input url "${COLOR_CYAN}新的订阅链接: ${COLOR_RESET}"
        if grep -Eq '^https?://[^[:space:]"]+$' <<<"$url"; then
            break
        fi
        log_warn "订阅链接格式不正确"
    done
    read_input name "${COLOR_CYAN}新的机场名称（留空保留原名）: ${COLOR_RESET}"

    tmp=$(mktemp "${ROOT_DIR}/.config.XXXXXX")
    tmp_files+=("$tmp")

    # 改订阅：保原缩进，链接/名称用环境变量传 awk，结果看退出码
    local rc=0
    MH_URL="$(sanitize_yaml "$url")" MH_NAME="$(sanitize_yaml "$name")" \
    awk -v re_pp="$RE_PROXY_PROVIDERS" -v target="$target" '
        function indent_of(s) { sub(/[^[:space:]].*$/, "", s); return s }
        BEGIN { url = ENVIRON["MH_URL"]; name = ENVIRON["MH_NAME"] }
        { lines[NR] = $0 }
        END {
            in_pp = 0; in_blk = 0; child = ""
            url_idx = 0; prefix_idx = 0; override_idx = 0
            for (i = 1; i <= NR; i++) {
                ln = lines[i]
                if (ln ~ re_pp) { in_pp = 1; continue }
                if (in_pp && ln ~ /^[^[:space:]#]/) { in_pp = 0; in_blk = 0 }
                if (!in_pp) continue
                if (ln ~ /^[[:space:]]+provider_[0-9]+:/) {
                    key = ln
                    sub(/^[[:space:]]+/, "", key)
                    sub(/[[:space:]].*$/, "", key)
                    in_blk = (key == target)
                    child = ""
                    continue
                }
                if (!in_blk) continue
                if (child == "" && ln !~ /^[[:space:]]*(#.*)?$/) child = indent_of(ln)
                if (url_idx == 0 && ln ~ /^[[:space:]]+url:/ && indent_of(ln) == child) url_idx = i
                if (prefix_idx == 0 && ln ~ /^[[:space:]]+additional-prefix:/) prefix_idx = i
                if (override_idx == 0 && ln ~ /^[[:space:]]+override:/ && indent_of(ln) == child) override_idx = i
            }
            for (i = 1; i <= NR; i++) {
                if (i == url_idx) {
                    print child "url: \"" url "\""
                    if (name != "" && prefix_idx == 0 && override_idx == 0) {
                        print child "override:"
                        print child "  additional-prefix: \"[" name "]\""
                    }
                    continue
                }
                if (name != "" && i == prefix_idx) {
                    print indent_of(lines[i]) "additional-prefix: \"[" name "]\""
                    continue
                }
                print lines[i]
                if (name != "" && prefix_idx == 0 && i == override_idx) {
                    print indent_of(lines[i]) "  additional-prefix: \"[" name "]\""
                }
            }
            if (url_idx == 0) exit 3
            if (name != "" && prefix_idx == 0 && override_idx == 0 && url_idx == 0) exit 4
        }
    ' "$CONFIG_FILE" >"$tmp" || rc=$?

    if ! grep -Eq "^[[:space:]]+${target}[[:space:]]*$" "$tmp"; then
        log_error "写入失败：目标订阅在结果中丢失，已中止（原配置未改动）"
        return 1
    fi
    if (( rc == 3 )); then
        log_error "写入失败：未能替换订阅链接（该订阅的 url 行格式与预期不同），已中止（原配置未改动）"
        return 1
    elif (( rc != 0 )); then
        log_error "写入失败：未能更新订阅名称，已中止（原配置未改动）"
        return 1
    fi

    commit_config "$tmp" "$bak" "修改订阅 $(printf '%02d' "$provider_num")"
}

# 订阅编号校验，防超长数字溢出
provider_num_valid() { # $1=输入
    [[ "$1" =~ ^[0-9]+$ ]] && (( ${#1} <= 6 ))
}

# 列出订阅并交互选择编号：结果写入全局 provider_total / provider_num / provider_target
select_provider() { # $1=动作词（修改/删除），用于提示语
    local num
    # 配置缺失时先说明真实原因，否则只会得到"没有任何订阅"这种与事实不符的提示
    if [[ ! -f "$CONFIG_FILE" ]]; then
        log_error "配置文件不存在：${CONFIG_FILE}"
        return 1
    fi
    provider_total=$(count_providers)
    if (( provider_total == 0 )); then
        log_error "当前没有任何订阅可供$1"
        return 1
    fi

    log_info "当前共有 ${provider_total} 个订阅："
    list_providers
    printf '\n'

    while true; do
        read_input num "${COLOR_CYAN}请输入要$1的编号（如 01）: ${COLOR_RESET}"
        num=${num#provider_}
        num=${num%:}
        if ! provider_num_valid "$num"; then
            log_warn "请输入纯数字编号（最多 6 位）"
            continue
        fi
        # 统一按十进制解析：输入的 08 / 09 若保留前导零，printf %02d 会当成八进制而报错
        num=$((10#$num))
        # 取配置中真实存在的键：编号按数值匹配，缩进与补零方式都不参与判断
        provider_target=$(provider_key "$num")
        if [[ -z "$provider_target" ]]; then
            log_warn "未找到编号为 $(printf '%02d' "$num") 的订阅"
            continue
        fi
        break
    done
    provider_num="$num"
}

# 交互删除指定订阅，必要时重编号。
delete_provider() {
    check_installation || return 1
    if [[ ! -f "$CONFIG_FILE" ]]; then
        log_error "配置文件不存在：${CONFIG_FILE}"
        return 1
    fi
    local total
    total=$(count_providers)
    if (( total == 0 )); then
        log_error "当前没有任何订阅可供删除"
        return 1
    fi
    # 删除前校验，避免删空
    if (( total <= 1 )); then
        log_error "至少需要保留一个订阅，当前仅剩 ${total} 个，无法删除"
        return 1
    fi

    local bak tmp tmp2 target
    bak=$(backup_config) || return 1
    select_provider "删除" || return 1
    target="$provider_target"

    tmp=$(mktemp "${ROOT_DIR}/.config.XXXXXX")
    tmp_files+=("$tmp")
    awk -v re_pp="$RE_PROXY_PROVIDERS" -v target="$target" '
        BEGIN { in_pp = 0; skipping = 0 }
        $0 ~ re_pp { in_pp = 1; print; next }
        in_pp && /^[^[:space:]#]/ { in_pp = 0; skipping = 0 }
        in_pp {
            if ($0 ~ /^[[:space:]]+provider_[0-9]+:/) {
                if ($1 == target) { skipping = 1; next }
                skipping = 0
                print
                next
            }
            if (skipping) next
            print
            next
        }
        { print }
    ' "$CONFIG_FILE" >"$tmp"

    tmp2=$(mktemp "${ROOT_DIR}/.config.XXXXXX")
    tmp_files+=("$tmp2")
    if has_provider_refs "$tmp"; then
        # 有外部引用时不重编号，保留编号空档以维持引用有效
        log_warn "配置中存在 provider 编号引用（如 use:），跳过重编号"
        cp -f -- "$tmp" "$tmp2" || { log_error "写入失败：无法生成临时文件"; return 1; }
    else
        awk -v re_pp="$RE_PROXY_PROVIDERS" '
            BEGIN { in_pp = 0; n = 0 }
            $0 ~ re_pp { in_pp = 1; print; next }
            in_pp && /^[^[:space:]#]/ { in_pp = 0 }
            in_pp && /^[[:space:]]+provider_[0-9]+:/ {
                n++
                sub(/provider_[0-9]+:/, sprintf("provider_%02d:", n))
            }
            { print }
        ' "$tmp" >"$tmp2"
    fi

    if ! grep -Eq "$RE_PROXY_PROVIDERS" "$tmp2"; then
        log_error "写入失败：结果中缺少 proxy-providers 段，已中止"
        return 1
    fi
    if [[ "$(count_providers "$tmp2")" -ne "$((total - 1))" ]]; then
        log_error "写入失败：订阅数量异常，已中止"
        return 1
    fi

    commit_config "$tmp2" "$bak" "删除订阅 $(printf '%02d' "$provider_num")" || return 1
    log_success "当前剩余 $(count_providers) 个订阅"
}

# 用默认配置覆盖当前配置并重建订阅。
reset_config() {
    check_installation || return 1
    if ! confirm "重置将用默认配置覆盖当前配置（已自动备份），确认？(y/N):" "n"; then
        log_warn "已取消重置"
        return 0
    fi
    ask_secret

    local bak idx=1 ans block="" block_file tmp merged
    bak=$(backup_config) || return 1
    [[ -n "$bak" ]] && log_success "原配置已备份：${bak}"

    check_network
    tmp=$(mktemp "${ROOT_DIR}/.config.XXXXXX")
    tmp_files+=("$tmp")
    # 先下到临时文件，校验后再替换，避免 -O 先截断
    if ! download_file "$CONFIG_URL" "$tmp" "默认配置"; then
        log_error "默认配置下载失败，现有配置未改动"
        return 1
    fi
    if [[ ! -s "$tmp" ]]; then
        log_error "下载的配置为空，现有配置未改动"
        return 1
    fi

    # 先校验上游配置本身，不通过就中止，现有配置保持不动
    if ! config_test "$tmp"; then
        log_error "上游默认配置未通过 mihomo 校验，已中止（现有配置未改动）"
        return 1
    fi

    while true; do
        block+=$(read_subscription "$idx")
        block+=$'\n'
        idx=$((idx + 1))
        read_input ans "${COLOR_CYAN}是否继续添加？回车继续，输入 n/N 结束: ${COLOR_RESET}"
        [[ "$ans" =~ ^[nN]$ ]] && break
    done

    block_file=$(mktemp "${ROOT_DIR}/.block.XXXXXX")
    tmp_files+=("$block_file")
    printf '%s' "$block" >"$block_file"

    merged=$(mktemp "${ROOT_DIR}/.config.XXXXXX")
    tmp_files+=("$merged")
    if ! inject_providers "$block_file" "$tmp" "$merged"; then
        log_error "订阅写入失败（现有配置未改动）"
        return 1
    fi

    # 密钥校验前注入
    if (( secret_enabled )); then
        ensure_controller_secret "$merged" >/dev/null || return 1
    else
        controller_secret=""
    fi

    if ! config_test "$merged"; then
        log_error "写入订阅后配置校验失败，已中止（现有配置未改动）"
        return 1
    fi

    commit_config "$merged" "$bak" "重置配置" || return 1

    detect_network_info
    echo
    hreq
    kv "面板地址" "${COLOR_GREEN}$(panel_url)${COLOR_RESET}"
    if [[ -n "$controller_secret" ]]; then
        kv "面板密钥" "${COLOR_GREEN}${controller_secret}${COLOR_RESET}"
    else
        kv "面板密钥" "${COLOR_YELLOW}未启用（面板无鉴权）${COLOR_RESET}"
    fi
    printf '%s\n' "${COLOR_YELLOW}注意：mixed-port 7890 不受密钥保护，建议用防火墙限制来源${COLOR_RESET}"
    hreq
}

# 非交互执行：启用 / 禁用 / 重新生成，全部走 commit_config 以复用校验与失败回滚。
secret_set() { # $1=on|off|reset
    check_installation || return 1
    if [[ ! -f "$CONFIG_FILE" ]]; then
        log_error "配置文件不存在：${CONFIG_FILE}，请先重新安装或恢复配置"
        return 1
    fi
    local action="$1" tmp bak
    tmp=$(mktemp "${ROOT_DIR}/.config.XXXXXX")
    tmp_files+=("$tmp")
    cp -f -- "$CONFIG_FILE" "$tmp" || { log_error "读取现有配置失败，已中止"; return 1; }

    case "$action" in
        on|reset)
            strip_controller_secret "$tmp" || return 1
            ensure_controller_secret "$tmp" >/dev/null || return 1
            bak=$(backup_config) || return 1
            commit_config "$tmp" "$bak" "面板密钥" || return 1
            # 密钥只上屏：kv 是纯 printf，不写文件也不经日志输出
            kv "面板密钥" "${COLOR_GREEN}${controller_secret}${COLOR_RESET}"
            ;;
        off)
            strip_controller_secret "$tmp" || return 1
            bak=$(backup_config) || return 1
            commit_config "$tmp" "$bak" "禁用面板密钥" || return 1
            warn_secret_disabled
            ;;
        *)
            log_error "未知操作：${action}（可选 on / off / reset）"
            return 1
            ;;
    esac
}

# 交互式管理面板密钥。
manage_secret() {
    check_installation || return 1
    local cur choice=""
    cur=$(read_controller_secret "$CONFIG_FILE")

    printf '\n'
    hreq
    if [[ -n "$cur" ]]; then
        kv "面板密钥" "${COLOR_GREEN}已启用  ${cur}${COLOR_RESET}"
    else
        kv "面板密钥" "${COLOR_YELLOW}未启用（面板无鉴权）${COLOR_RESET}"
    fi
    kv "面板地址" "${COLOR_GREEN}$(panel_url)${COLOR_RESET}"
    hr
    printf '%s\n' "${COLOR_GREEN}1${COLOR_RESET}. 启用并生成新密钥"
    printf '%s\n' "${COLOR_GREEN}2${COLOR_RESET}. 禁用（移除密钥）"
    printf '%s\n' "${COLOR_GREEN}3${COLOR_RESET}. 重新生成密钥"
    hr

    read_input choice "${COLOR_CYAN}请输入选项 (1/2/3): ${COLOR_RESET}"
    case "$choice" in
        1) secret_set on ;;
        2) secret_set off ;;
        3) secret_set reset ;;
        *) log_warn "无效选项"; return 1 ;;
    esac
}

# 配置管理菜单
config_menu() {
    check_installation || return 1
    hreq
    printf '%s\n' "${COLOR_CYAN}操作说明${COLOR_RESET}"
    printf '%s\n' "1. 订阅编号从 01 开始依次排列"
    printf '%s\n' "2. 订阅不能全部删除，至少保留一个"
    printf '%s\n' "3. 所有写操作前自动备份配置${COLOR_RESET}"
    hr
    printf '%s\n' "${COLOR_GREEN}1${COLOR_RESET}. 新增机场订阅"
    printf '%s\n' "${COLOR_GREEN}2${COLOR_RESET}. 修改机场订阅"
    printf '%s\n' "${COLOR_GREEN}3${COLOR_RESET}. 删除机场订阅"
    printf '%s\n' "${COLOR_GREEN}4${COLOR_RESET}. 重置配置文件"
    printf '%s\n' "${COLOR_GREEN}5${COLOR_RESET}. 面板密钥（启用/禁用/更换）"
    hr

    local choice=""
    read_input choice "${COLOR_CYAN}输入选项数字: ${COLOR_RESET}"
    case "$choice" in
        1) add_provider     ;;
        2) modify_provider  ;;
        3) delete_provider  ;;
        4) reset_config     ;;
        5) manage_secret    ;;
        *) log_warn "无效选项" ;;
    esac
}

# 重装：下载调用 install.sh，原地重装不搬目录
reinstall_mihomo() {
    check_network

    local old="${ROOT_DIR}.old" tmp
    if [[ -d "$ROOT_DIR" ]]; then
        log_warn "检测到已存在的安装：${ROOT_DIR}"
        if ! confirm "重新安装将覆盖程序目录（服务会短暂中断），下一步可选择是否保留并备份现有配置，是否继续？(y/N):" "n"; then
            log_warn "已取消安装"
            return 0
        fi
        # 旧重装残留不静默删，交用户确认
        if [[ -d "$old" ]]; then
            log_warn "检测到旧版重装留下的暂存目录：${old}"
            log_warn "取回其中的订阅后即可删除：rm -rf -- ${old}"
        fi
        # 不提前停服务、不搬目录
    fi

    tmp=$(mktemp /tmp/mihomo-install.XXXXXX)
    tmp_files+=("$tmp")

    # 先下载再校验，最后才执行
    if ! download_file "$INSTALL_URL" "$tmp" "安装脚本"; then
        log_error "安装脚本下载失败，现有安装未改动"
        return 1
    fi
    if ! bash -n "$tmp" 2>/dev/null; then
        log_error "安装脚本语法校验失败，已放弃执行，现有安装未改动"
        return 1
    fi

    # 安装脚本固定从 main 取管理脚本与配套文件，重装不传任何位置参数。
    if bash "$tmp"; then
        rm -f -- "$tmp"
        # 管理脚本可能已被覆盖，重新加载以避免继续执行旧文件残留
        if [[ -x "$SHELL_FILE" ]]; then
            log_success "安装完成，重新加载管理脚本..."
            exec "$SHELL_FILE"
        fi
        return 0
    fi

    log_error "安装流程未完成，请检查上方错误输出"
    log_info "可执行 $(log_view_cmd) 查看服务日志；配置备份在 ${CONFIG_FILE}.bak"
    return 1
}

# 候选资产基名，amd64 优先 compatible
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

# 下载校验并替换内核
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

# 更新内核，失败回滚并给手动恢复命令
rollback_binary() { # $1=备份路径
    local bak="$1"
    if cp -f -- "$bak" "$BIN_FILE" && chmod +x "$BIN_FILE"; then
        log_warn "已回滚到原二进制：${bak}"
        return 0
    fi
    log_error "回滚失败，请手动恢复：cp -f ${bak} ${BIN_FILE} && chmod +x ${BIN_FILE}"
    return 1
}

# 原子写版本记录，全部成功后调用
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

download_and_install() { # $1=alpha|stable $2=已查到的版本号（可选）
    local bak was_running=0

    channel="$1"
    detect_arch || return 1
    check_network
    fetch_mihomo_binary "${2:-}" || return 1

    # 备份→停服→替换→启动→写版本记录，失败回滚
    bak="${BIN_FILE}.bak"
    cp -f -- "$BIN_FILE" "$bak" || { log_error "备份现有二进制失败"; return 1; }
    # 记住更新前状态：原本停止的服务更新后保持停止，不擅自拉起
    if [[ "$init_sys" != "unknown" ]] && service_is_active; then
        was_running=1
    fi
    service_do stop >/dev/null 2>&1 || true
    if ! mv -f -- "${ROOT_DIR}/${base}" "$BIN_FILE"; then
        log_error "替换二进制失败"
        rollback_binary "$bak" || true
        if (( was_running )); then
            service_do start >/dev/null 2>&1 || true
        fi
        return 1
    fi
    if ! chmod +x "$BIN_FILE"; then
        log_error "设置可执行权限失败：${BIN_FILE}，正在回滚"
        rollback_binary "$bak" || true
        if (( was_running )); then
            service_do start >/dev/null 2>&1 || true
        fi
        return 1
    fi

    # init 未知时无法托管服务，替换完直接结束
    if [[ "$init_sys" == "unknown" ]]; then
        if ! write_version_file "$version"; then
            log_error "写入版本记录失败：${VERSION_FILE}，正在回滚"
            rollback_binary "$bak" || true
            return 1
        fi
        log_warn "未识别 init 系统，跳过服务重启；请手动重启以生效"
        log_success "更新完成，当前版本：${version}（$(channel_name "$channel")）"
        return 0
    fi

    # 原本停止：不启动、不做运行确认，写完版本记录即完成
    if (( ! was_running )); then
        if ! write_version_file "$version"; then
            log_error "写入版本记录失败：${VERSION_FILE}，正在回滚"
            rollback_binary "$bak" || true
            return 1
        fi
        log_success "更新完成，当前版本：${version}（$(channel_name "$channel")）"
        log_info "服务原本处于停止状态，已保持停止；需要时在菜单中启动"
        return 0
    fi

    if ! service_do start; then
        log_error "新版本启动失败，正在回滚"
        rollback_binary "$bak" || true
        service_do start >/dev/null 2>&1 || true
        return 1
    fi
    if ! wait_active 10; then
        log_error "新版本未正常运行，正在回滚"
        rollback_binary "$bak" || true
        service_do start >/dev/null 2>&1 || true
        return 1
    fi

    if ! write_version_file "$version"; then
        log_error "写入版本记录失败：${VERSION_FILE}，正在回滚"
        service_do stop >/dev/null 2>&1 || true
        rollback_binary "$bak" || true
        service_do start >/dev/null 2>&1 || true
        return 1
    fi
    log_success "更新完成，当前版本：${version}（$(channel_name "$channel")）"
}

# 判断更新方向，版本无法解析中止防降级
version_update_decision() { # $1=当前 $2=远端 $3=通道
    local cur="$1" lat="$2" ch="$3"
    if [[ "$ch" == "alpha" ]]; then
        [[ "$cur" == "$lat" ]] && printf 'same' || printf 'different'
        return 0
    fi
    cur="${cur#v}"; cur="${cur%%+*}"
    lat="${lat#v}"; lat="${lat%%+*}"
    if ! is_semver "$cur" || ! is_semver "$lat"; then
        printf 'unknown'
        return 0
    fi
    case "$(compare_semver "$lat" "$cur")" in
        1)  printf 'upgrade' ;;
        0)  printf 'same' ;;
        *)  printf 'block' ;;
    esac
}

# 检查并更新 mihomo 内核。
update_mihomo() {
    check_installation || return 1
    local current latest
    if [[ ! -f "$VERSION_FILE" ]]; then
        log_error "缺少版本记录文件：${VERSION_FILE}"
        return 1
    fi
    current=$(cat "$VERSION_FILE" 2>/dev/null || true)
    current="${current//[[:space:]]/}"
    if [[ -z "$current" ]]; then
        log_error "版本记录为空，请重新安装"
        return 1
    fi

    channel=$(detect_channel "$current")

    log_info "当前版本：${current}（$(channel_name "$channel")），正在检查更新..."
    check_network
    if [[ "$channel" == "alpha" ]]; then
        latest=$(fetch_alpha_version) || { log_error "获取最新版本失败，请检查网络"; return 1; }
    else
        latest=$(fetch_latest_version) || { log_error "获取最新版本失败，请检查网络"; return 1; }
    fi

    # 远端更旧阻止降级，无法解析中止
    case "$(version_update_decision "$current" "$latest" "$channel")" in
        same)
            log_info "当前已是最新版本，无需更新"
            return 0
            ;;
        block)
            log_warn "远端版本 ${latest} 不比当前 ${current} 新，已阻止降级"
            return 0
            ;;
        unknown)
            log_error "版本号无法解析（当前 ${current}，远端 ${latest}），已中止更新"
            log_info "请检查版本记录 ${VERSION_FILE} 是否为三段式版本号（如 1.19.35），修复后重试"
            return 1
            ;;
        upgrade)
            log_info "检测到新版本：${latest}（当前 ${current}）"
            ;;
        *)
            log_info "检测到不同版本：${latest}（当前 ${current}）"
            ;;
    esac
    if ! confirm "是否升级到该版本？(y/N):" "n"; then
        log_warn "已取消升级"
        return 0
    fi
    download_and_install "$channel" "$latest"
}

# 在正式版与测试版之间切换内核。
switch_version() {
    check_installation || return 1
    local current choice=""
    if [[ ! -f "$VERSION_FILE" ]]; then
        log_error "缺少版本记录文件，请重新安装"
        return 1
    fi
    current=$(cat "$VERSION_FILE" 2>/dev/null || true)
    channel=$(detect_channel "$current")

    hreq
    printf '当前内核版本: %s，%s\n' "$current" "$(channel_name "$channel")"
    hr
    printf '%s\n' "${COLOR_GREEN}1${COLOR_RESET}. 正式版（stable）"
    printf '%s\n' "${COLOR_GREEN}2${COLOR_RESET}. 测试版（alpha）"
    hr

    read_input choice "${COLOR_CYAN}请输入选项 (1/2): ${COLOR_RESET}"
    case "$choice" in
        1)
            if [[ "$channel" == "stable" ]]; then
                log_warn "当前已是内核正式版，无需重复操作"
                return 0
            fi
            log_info "准备切换到内核正式版"
            download_and_install stable
            ;;
        2)
            if [[ "$channel" == "alpha" ]]; then
                log_warn "当前已是内核测试版，无需重复操作"
                return 0
            fi
            log_info "准备切换到内核测试版"
            download_and_install alpha
            ;;
        *) log_warn "无效选项" ;;
    esac
}

# 判断内核进程是否运行（0 在/1 不在/2 无法判断）
mihomo_process_running() {
    local d exe
    if [[ -d /proc ]]; then
        for d in /proc/[0-9]*; do
            exe=$(readlink "${d}/exe" 2>/dev/null) || continue
            if [[ "$exe" == "$BIN_FILE" || "$exe" == "${BIN_FILE} (deleted)" ]]; then
                return 0
            fi
        done
        return 1
    fi
    if command_exists pgrep; then
        pgrep -f "^${BIN_FILE}( |$)" >/dev/null 2>&1
        return $?
    fi
    return 2
}

# 清旧 sysctl 两行转发设置，grep 退出码 1 是过滤后为空
clean_legacy_sysctl() { # $1=旧文件路径
    local legacy="$1" tmp rc=0
    [[ -f "$legacy" ]] || return 0
    tmp=$(mktemp) || return 1
    tmp_files+=("$tmp")
    grep -Ev '^[[:space:]]*net\.(ipv4\.ip_forward|ipv6\.conf\.all\.forwarding)[[:space:]]*=[[:space:]]*1[[:space:]]*(#.*)?$' \
        "$legacy" >"$tmp" 2>/dev/null || rc=$?
    if (( rc > 1 )); then
        log_error "读取 ${legacy} 失败，未清理其中的转发设置"
        return 1
    fi
    if [[ -s "$tmp" ]]; then
        if cat "$tmp" >"$legacy" 2>/dev/null; then
            log_warn "已从 ${legacy} 移除本脚本写入的转发设置，文件内其他内容已保留"
            return 0
        fi
        log_error "写回 ${legacy} 失败"
        return 1
    fi
    if rm -f -- "$legacy"; then
        log_warn "已移除 ${legacy}（如需保留 IP 转发请自行恢复）"
        return 0
    fi
    log_error "删除 ${legacy} 失败"
    return 1
}

# 卸载 mihomo 及其服务、面板与管理脚本。
uninstall_mihomo() {
    # 卸载不依赖安装完整性：二进制丢失或安装中断后仍需能够清理残留
    local old="${ROOT_DIR}.old"
    if [[ ! -d "$ROOT_DIR" && ! -d "$old" && ! -f "$SERVICE_SYSTEMD" \
          && ! -f "$SERVICE_OPENRC" && ! -f "$SHELL_FILE" ]]; then
        log_warn "未检测到任何 mihomo 残留，无需卸载"
        return 0
    fi
    log_error "警告：卸载将删除 ${ROOT_DIR} 下全部内容（含配置文件与订阅）"
    if ! confirm "确认卸载 mihomo？(y/N):" "n"; then
        log_warn "已取消卸载"
        return 0
    fi
    # 卸载先问是否保留订阅，默认不保留
    local keep_config="n" keep_path
    if [[ -f "$CONFIG_FILE" ]] && confirm "是否保留订阅配置文件？(y/N):" "n"; then
        keep_config="y"
    fi

    # 先保留订阅再动服务，防半卸载
    if [[ "$keep_config" == "y" ]]; then
        keep_path="$(dirname "$ROOT_DIR")/mihomo-config.yaml.bak"
        if ! cp -f -- "$CONFIG_FILE" "$keep_path" 2>/dev/null || ! chmod 600 "$keep_path" 2>/dev/null; then
            log_error "订阅配置保留失败，已中止卸载（服务与原配置均未改动）"
            log_info "请检查磁盘空间与 ${keep_path} 是否可写，处理后再卸载"
            return 1
        fi
        log_info "订阅配置已保留：${keep_path}（含面板密钥，注意保密）"
    fi

    local failures=0 proc_rc=0
    if [[ "$init_sys" == "unknown" ]]; then
        # 停不了服务且进程还在则中止卸载
        mihomo_process_running || proc_rc=$?
        if (( proc_rc == 0 )); then
            log_error "检测到 mihomo 进程仍在运行，且无法识别 init 系统来停止它"
            log_info "请先手动停止该进程，再重新卸载"
            return 1
        elif (( proc_rc == 2 )); then
            log_error "无法判断 mihomo 进程是否在运行（缺少 /proc 与 pgrep），已中止卸载"
            log_info "请确认进程已停止后，再重新卸载"
            return 1
        fi
        log_warn "未识别 init 系统，跳过服务停止与自启处理"
    else
        log_info "正在停止服务..."
        service_do stop >/dev/null 2>&1 || true
        # 确认进程消失才删文件
        local waited=0
        while (( waited < 5 )); do
            proc_rc=0
            mihomo_process_running || proc_rc=$?
            (( proc_rc == 1 )) && break
            sleep 1
            waited=$((waited + 1))
        done
        if (( proc_rc == 0 )); then
            log_error "mihomo 进程仍在运行，已中止卸载（文件未删除）"
            log_info "请手动停止服务后重试：$(log_view_cmd)"
            return 1
        elif (( proc_rc == 2 )) && service_is_active; then
            log_error "服务仍处于运行状态，已中止卸载（文件未删除）"
            return 1
        fi
        service_enable_toggle disable >/dev/null 2>&1 || true
    fi

    # 尽力而为，不因单步失败中断
    if [[ "$init_sys" == "systemd" ]]; then
        systemctl disable --now mihomo-logclean.timer >/dev/null 2>&1 || true
    fi
    rm -f -- "$LOGCLEAN_SERVICE" "$LOGCLEAN_TIMER" "$LOGCLEAN_PERIODIC" || true
    # 旧版本写过的脚本日志已废弃，卸载时一并清掉
    rm -f -- "$LEGACY_LOG_FILE" "$LEGACY_INSTALL_LOG" || true
    rm -f -- "$SERVICE_SYSTEMD" || failures=$((failures + 1))
    rm -f -- "$SERVICE_OPENRC" || failures=$((failures + 1))
    # 防误删：只删至少两层的绝对路径
    if [[ "$ROOT_DIR" == /*/* ]]; then
        rm -rf -- "$ROOT_DIR" || failures=$((failures + 1))
    else
        log_error "拒绝删除危险路径：${ROOT_DIR}"
    fi
    # 重装时暂存的旧目录（成功安装后也会保留，可能含用户旧配置），随卸载一并清除
    if [[ -d "$old" ]]; then
        log_warn "将一并删除暂存的旧目录（含可能的旧配置）：${old}"
        rm -rf -- "$old" || failures=$((failures + 1))
        log_info "已移除暂存目录：${old}"
    fi
    if [[ -f "$SYSCTL_FILE" ]]; then
        rm -f -- "$SYSCTL_FILE" || failures=$((failures + 1))
        log_warn "已移除 ${SYSCTL_FILE}（如需保留 IP 转发请自行恢复）"
    fi
    # 旧 sysctl 只删本脚本两行
    clean_legacy_sysctl "$SYSCTL_FILE_LEGACY" || failures=$((failures + 1))
    if [[ "$init_sys" == "systemd" ]]; then
        systemctl daemon-reload >/dev/null 2>&1 || true
    fi

    if (( failures == 0 )) && [[ ! -d "$ROOT_DIR" && ! -d "$old" ]]; then
        log_success "mihomo 卸载完成"
        printf '\n%s\n' "后续清理（如需）："
        printf '%s\n' "rm -f ${SHELL_FILE} ${SHELL_FILE}.bak    # 删除本脚本及其备份"
        printf '%s\n' "unset http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY"
    else
        log_error "卸载未完全成功（失败步骤 ${failures} 个），请手动检查残留"
        return 1
    fi
}

# 判断三段式 SemVer
is_semver() {
    # 后缀只允许一段标识符（可含点号），拒绝 -beta-beta 这类重复后缀。
    [[ "${1:-}" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z][0-9A-Za-z.]*)?$ ]]
}

# SemVer 比较，输出 1/0/-1
compare_semver() {
    local left_version="$1"
    local right_version="$2"
    local left_core left_pre right_core right_pre
    local -a left_parts
    local -a right_parts
    local index

    is_semver "$left_version" || return 1
    is_semver "$right_version" || return 1

    # 先剥离预发布后缀，数字主体仍按三段数值比较。
    left_core="${left_version%%-*}"
    right_core="${right_version%%-*}"
    left_pre="${left_version#"$left_core"}"
    right_pre="${right_version#"$right_core"}"

    IFS='.' read -r -a left_parts <<<"$left_core"
    IFS='.' read -r -a right_parts <<<"$right_core"

    for index in 0 1 2; do
        if (( left_parts[index] > right_parts[index] )); then
            printf '1'
            return 0
        fi
        if (( left_parts[index] < right_parts[index] )); then
            printf '%s' '-1'
            return 0
        fi
    done

    # 数字主体相等：正式版（无后缀）高于预发布版。
    if [[ -z "$left_pre" && -n "$right_pre" ]]; then
        printf '1'
        return 0
    fi
    if [[ -n "$left_pre" && -z "$right_pre" ]]; then
        printf '%s' '-1'
        return 0
    fi
    # 预发布版逐段比较
    local -a left_ids right_ids
    local l r
    IFS='.' read -r -a left_ids <<<"${left_pre#-}"
    IFS='.' read -r -a right_ids <<<"${right_pre#-}"
    for ((index = 0; index < ${#left_ids[@]} || index < ${#right_ids[@]}; index++)); do
        if (( index >= ${#left_ids[@]} )); then printf '%s' '-1'; return 0; fi
        if (( index >= ${#right_ids[@]} )); then printf '1'; return 0; fi
        l="${left_ids[index]}"
        r="${right_ids[index]}"
        [[ "$l" == "$r" ]] && continue
        if [[ "$l" =~ ^[0-9]+$ && "$r" =~ ^[0-9]+$ ]]; then
            if (( 10#$l > 10#$r )); then printf '1'; return 0; fi
            if (( 10#$l < 10#$r )); then printf '%s' '-1'; return 0; fi
            continue
        fi
        if [[ "$l" =~ ^[0-9]+$ ]]; then printf '%s' '-1'; return 0; fi
        if [[ "$r" =~ ^[0-9]+$ ]]; then printf '1'; return 0; fi
        if [[ "$l" > "$r" ]]; then printf '1'; else printf '%s' '-1'; fi
        return 0
    done
    printf '0'
}

# 静态提取候选脚本 SCRIPT_VERSION
extract_script_version() {
    local candidate_file="${1:-}"
    local candidate_version

    if [[ -z "$candidate_file" || ! -f "$candidate_file" || -L "$candidate_file" ]]; then
        return 1
    fi

    # 赋值统计锚定行首，防算到检查器自身
    if ! candidate_version="$(awk '
        /^[[:space:]]*(readonly[[:space:]]+|declare[[:space:]]+|export[[:space:]]+)?SCRIPT_VERSION[[:space:]]*\+?=/ {
            assignment_count++
        }
        /^readonly SCRIPT_VERSION=/ {
            declaration_count++
            if ($0 !~ /^readonly SCRIPT_VERSION="[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z][0-9A-Za-z.]*)?"$/) {
                invalid_declaration = 1
                next
            }
            version = $0
            sub(/^readonly SCRIPT_VERSION="/, "", version)
            sub(/"$/, "", version)
        }
        END {
            if (assignment_count != 1 || declaration_count != 1 || invalid_declaration) {
                exit 1
            }
            print version
        }
    ' "$candidate_file")"; then
        return 1
    fi

    printf '%s\n' "$candidate_version"
}

# 静态读文件头 ver
extract_header_version() {
    local script_file="${1:-}"
    local header_version

    if [[ -z "$script_file" || ! -f "$script_file" ]]; then
        return 1
    fi
    if ! header_version="$(awk '
        /^# ver[[:space:]]*:/ {
            line = $0
            sub(/^# ver[[:space:]]*:[[:space:]]*/, "", line)
            sub(/[[:space:]]+$/, "", line)
            print line
            exit
        }
    ' "$script_file")"; then
        return 1
    fi
    [[ -n "$header_version" ]] || return 1
    printf '%s\n' "$header_version"
}

# 取 main 提交 SHA 锁定下载地址
fetch_pinned_commit() {
    local repository="${1:-}"
    local prefix commit_sha response
    local -a ordered=()

    if [[ ! "$repository" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
        return 1
    fi

    # 已知直连不通时镜像在前，不先白等直连；单次超时收紧到 10 秒。
    if [[ "$use_cdn" == true ]]; then
        ordered=("${MIRRORS[@]}" "")
    else
        ordered=("" "${MIRRORS[@]}")
    fi

    # 首选 info/refs 锁定 SHA，不占 API 限额；锚定 refs/heads/main 行尾
    for prefix in "${ordered[@]}"; do
        commit_sha="$(http_get "${prefix:+${prefix}/}https://github.com/${repository}.git/info/refs?service=git-upload-pack" 4 10 \
            | tr '\0' '\n' \
            | awk '!found && match($0, /[0-9a-f]{40} refs\/heads\/main$/) { print substr($0, RSTART, 40); found = 1 }')" || commit_sha=""
        if [[ "$commit_sha" =~ ^[0-9a-f]{40}$ ]]; then
            printf '%s\n' "$commit_sha"
            return 0
        fi
    done

    # 兜底：info/refs 不可达时走 api.github.com（需要 jq 解析），同样试镜像。
    command_exists jq || return 1
    for prefix in "${ordered[@]}"; do
        if ! response="$(http_get "${prefix:+${prefix}/}https://api.github.com/repos/${repository}/commits/main" 4 10)"; then
            continue
        fi
        if commit_sha="$(jq -er '.sha | strings | select(test("^[0-9a-f]{40}$"))' <<<"$response" 2>/dev/null)"; then
            printf '%s\n' "$commit_sha"
            return 0
        fi
    done
    return 1
}

# 更新管理脚本自身，保留 .bak
update_shell() {
    local work_dir
    local candidate_file
    local source_url
    local pinned_commit
    local remote_version
    local header_version
    local installed_version
    local comparison

    check_network
    log_info "正在检查管理脚本更新..."
    log_info "脚本来源：GitHub main 分支，自更新固定使用该分支"

    # 候选脚本放在本次创建的私有临时目录中，由 EXIT Trap 统一回收。
    if ! work_dir="$(mktemp -d /tmp/mihomo-update.XXXXXX 2>/dev/null)"; then
        log_error "无法创建临时目录，更新取消"
        return 1
    fi
    tmp_files+=("$work_dir")
    candidate_file="${work_dir}/mihomo.sh"

    # 优先锁定到具体提交，避免"先查版本、再下载浮动地址"造成制品与版本错位。
    if pinned_commit="$(fetch_pinned_commit "$SHELL_REPO")"; then
        source_url="https://raw.githubusercontent.com/${SHELL_REPO}/${pinned_commit}/mihomo.sh"
        log_info "已锁定远端提交：${pinned_commit}"
    else
        source_url="$SHELL_URL"
        log_warn "无法锁定远端提交（GitHub 不可达），改用分支地址下载，本次制品不可复现"
    fi

    if ! download_file "$source_url" "$candidate_file" "管理脚本"; then
        log_error "管理脚本下载失败，更新取消"
        return 1
    fi

    # 候选文件属于不可信输入：只做静态检查，绝不 source、eval 或执行它。
    if ! bash -n "$candidate_file" 2>/dev/null; then
        log_error "候选脚本语法校验失败，更新取消"
        return 1
    fi
    if ! remote_version="$(extract_script_version "$candidate_file")"; then
        log_error "候选脚本缺少唯一且格式正确的 SCRIPT_VERSION 声明，更新取消"
        return 1
    fi
    if ! header_version="$(extract_header_version "$candidate_file")"; then
        log_error "候选脚本缺少文件头 ver 字段，更新取消"
        return 1
    fi
    if [[ "$header_version" != "$remote_version" ]]; then
        log_error "候选脚本版本元数据不一致（头部 ${header_version}，常量 ${remote_version}），更新取消"
        return 1
    fi

    if ! comparison="$(compare_semver "$remote_version" "$SCRIPT_VERSION")"; then
        log_error "版本号无法比较（远端 ${remote_version}，本地 ${SCRIPT_VERSION}），更新取消"
        return 1
    fi
    case "$comparison" in
        0)
            log_info "当前已是最新版本（${SCRIPT_VERSION}）"
            return 0
            ;;
        -1)
            log_warn "远端版本 ${remote_version} 低于本地 ${SCRIPT_VERSION}，已阻止降级"
            return 1
            ;;
    esac

    log_info "发现新版本：${remote_version}（当前 ${SCRIPT_VERSION}）"
    if ! confirm "是否更新管理脚本？(y/N):" "n"; then
        log_warn "已取消更新"
        return 0
    fi

    if ! cp -f -- "$SHELL_FILE" "${SHELL_FILE}.bak" 2>/dev/null; then
        log_error "备份现有脚本失败，更新取消"
        return 1
    fi
    if ! atomic_install "$candidate_file" "$SHELL_FILE" 755; then
        log_error "写入 ${SHELL_FILE} 失败，已保留原脚本"
        return 1
    fi

    # 复核安装结果：只静态读取版本，不以 root 身份执行刚下载的脚本。
    if ! installed_version="$(extract_script_version "$SHELL_FILE")" \
        || [[ "$installed_version" != "$remote_version" ]]; then
        log_error "安装后版本复核失败，正在回滚"
        if cp -f -- "${SHELL_FILE}.bak" "$SHELL_FILE" 2>/dev/null; then
            log_warn "已回滚到原版本 ${SCRIPT_VERSION}"
        else
            log_error "回滚失败，请手动恢复：cp -f ${SHELL_FILE}.bak ${SHELL_FILE}"
        fi
        return 1
    fi

    hash -r 2>/dev/null || true
    log_success "管理脚本已更新：${SCRIPT_VERSION} -> ${remote_version}"
    log_info "如新版异常，回滚命令：cp -f ${SHELL_FILE}.bak ${SHELL_FILE}"

    if [[ ! -x "$SHELL_FILE" ]]; then
        log_error "新脚本缺少可执行权限，请手动执行：chmod 755 ${SHELL_FILE}"
        return 1
    fi

    # 覆盖后 exec 新脚本，防新旧混跑
    log_info "正在运行新版本..."

    # exec 前手动清临时目录，锁由新进程接管
    local held_dir="$lock_held_dir"
    lock_held_dir=""
    cleanup
    lock_held_dir="$held_dir"

    # execfail 让 exec 失败时返回而不是直接退出，便于提示后保留当前进程可用。
    shopt -s execfail
    exec "$SHELL_FILE" || true
    shopt -u execfail
    log_error "启动新版本失败，请手动运行：${SHELL_FILE}"
    return 1
}

# 等待用户按回车返回主菜单。
pause_menu() {
    local _=""
    printf '\n%s' "${COLOR_CYAN}按回车返回主菜单${COLOR_RESET}"
    IFS= read -r _ || true
}

# 页头与使用说明
print_header() {
    hreq
    printf '%s名  称%s %s v%s\n' "$COLOR_CYAN" "$COLOR_RESET" "$SCRIPT_NAME" "$SCRIPT_VERSION"
    printf '%s作  者%s %s\n' "$COLOR_CYAN" "$COLOR_RESET" "$SCRIPT_AUTHOR"
    hr
    printf '%s说  明%s\n' "$COLOR_CYAN" "$COLOR_RESET"
    printf '1. %s\n' "$USAGE_NOTE_1"
    printf '2. %s\n' "$USAGE_NOTE_2"
    hreq
}

# 渲染交互主菜单。
menu() {
    local input=""
    while true; do
        clear 2>/dev/null || true
        print_header
        printf '%s%2d%s. %s\n' "$COLOR_GREEN" 1  "$COLOR_RESET" "安装 mihomo"
        printf '%s%2d%s. %s\n' "$COLOR_GREEN" 2  "$COLOR_RESET" "更新 mihomo"
        printf '%s%2d%s. %s\n' "$COLOR_GREEN" 3  "$COLOR_RESET" "卸载 mihomo"
        hr
        printf '%s%2d%s. %s\n' "$COLOR_GREEN" 4  "$COLOR_RESET" "启动 mihomo"
        printf '%s%2d%s. %s\n' "$COLOR_GREEN" 5  "$COLOR_RESET" "停止 mihomo"
        printf '%s%2d%s. %s\n' "$COLOR_GREEN" 6  "$COLOR_RESET" "重启 mihomo"
        hr
        printf '%s%2d%s. %s\n' "$COLOR_GREEN" 7  "$COLOR_RESET" "启用开机自启"
        printf '%s%2d%s. %s\n' "$COLOR_GREEN" 8  "$COLOR_RESET" "禁用开机自启"
        printf '%s%2d%s. %s\n' "$COLOR_GREEN" 9  "$COLOR_RESET" "切换内核通道"
        hr
        printf '%s%2d%s. %s\n' "$COLOR_GREEN" 10 "$COLOR_RESET" "配置管理"
        printf '%s%2d%s. %s\n' "$COLOR_GREEN" 12 "$COLOR_RESET" "更新脚本"
        printf '%s%2d%s. %s\n' "$COLOR_GREEN" 0  "$COLOR_RESET" "退出脚本"
        hreq
        show_status
        hreq

        read_input input "${COLOR_CYAN}请选择操作: ${COLOR_RESET}"
        case "$input" in
            1)  reinstall_mihomo        || true ;;
            2)  update_mihomo           || true ;;
            3)  uninstall_mihomo        || true ;;
            4)  service_action start    || true ;;
            5)  service_action stop     || true ;;
            6)  service_action restart  || true ;;
            7)  service_action enable   || true ;;
            8)  service_action disable  || true ;;
            9)  switch_version          || true ;;
            10) config_menu             || true ;;
            12) update_shell            || true ;;
            0|q|Q|exit) exit 0 ;;
            *)  log_warn "无效选项，请重新选择" ;;
        esac
        pause_menu
    done
}

# 入口：交互菜单，无子命令
main() {
    # 颜色必须在任何日志、菜单和分隔线输出之前完成初始化。
    setup_colors

    if (( $# > 0 )); then
        log_error "本脚本不提供命令行子命令，请直接运行 ${0##*/} 进入交互菜单"
        exit 2
    fi

    detect_distro
    acquire_lock

    menu
}

main "$@"
