#!/usr/bin/env bash

# --------------------------------------------------
# name   : tests/smoke.sh
# desc   : 静态自检 —— 结构 / 语法 / 行尾 / 版本 / 固定 main 来源 / 内核通道 / 关键路径回归
#          不安装、不改系统、不需要 root，本地与 CI 共用同一份
# usage  : bash tests/smoke.sh
# 发布模型：
#   脚本与配套文件固定从 GitHub main 分支获取，不提供脚本通道选择；
#   mihomo 内核通道 stable / alpha 独立保留；版本号为三段式 X.Y.Z。
# --------------------------------------------------

# 必须用 bash 运行：dash/sh 不支持 [[ ]] 与数组。
if [ -z "${BASH_VERSION:-}" ]; then
    printf '%s\n' '错误：请使用 bash 运行本脚本' >&2
    exit 1
fi

set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly ROOT_DIR
readonly -a FILES=(install.sh mihomo.sh)
readonly -a ASSETS=(config.yaml mihomo.service mihomo.openrc)

FAILED=0
ok()  { printf '  \033[32m[ OK ]\033[0m %s\n' "$*"; }
bad() { printf '  \033[31m[FAIL]\033[0m %s\n' "$*"; FAILED=$((FAILED + 1)); }
warn(){ printf '  \033[33m[WARN]\033[0m %s\n' "$*"; }
title(){ printf '\n%s\n' "$*"; }

# 读取头部版本号与 SCRIPT_VERSION 常量，输出 "<header> <const>"。
read_versions() { # $1=文件
    local header const
    header="$(awk '/^# ver[[:space:]]*:/ { v=$0; sub(/^# ver[[:space:]]*:[[:space:]]*/, "", v); sub(/[[:space:]]+$/, "", v); print v; exit }' "$1")"
    const="$(awk -F'"' '/^readonly SCRIPT_VERSION=/ { print $2; exit }' "$1")"
    printf '%s %s\n' "$header" "$const"
}

# ---------- 1. 根目录资源 ----------
# install.sh 通过 CONFIG_URL / SERVICE_URL_* 从仓库根目录下载，缺失即安装失败。
title '1/17 根目录资源'
for a in "${ASSETS[@]}"; do
    if [[ ! -f "${ROOT_DIR}/${a}" ]]; then
        bad "缺少 ${a}"
        continue
    fi
    ok "存在 ${a}"
    if [[ "$(tr -cd '\r' < "${ROOT_DIR}/${a}" | wc -c | tr -d ' ')" -eq 0 ]]; then
        ok "LF ${a}"
    else
        bad "${a} 含 CRLF（mihomo.service 带 \\r 会导致 systemd 启动失败）"
    fi
done

# ---------- 2. 目录结构 ----------
title '2/17 目录结构（根目录单一来源）'
for f in "${FILES[@]}"; do
    if [[ -f "${ROOT_DIR}/${f}" ]]; then
        ok "存在 ${f}"
    else
        bad "缺失 ${f}"
    fi
done
for d in mihomo mihomo_beta tools; do
    if [[ -d "${ROOT_DIR}/${d}" ]]; then
        bad "存在旧目录 ${d}/（通道改由分支承载，不应再出现）"
    else
        ok "无旧目录 ${d}/"
    fi
done

# ---------- 3. 语法 ----------
title '3/17 bash 语法'
for f in "${FILES[@]}"; do
    [[ -f "${ROOT_DIR}/${f}" ]] || continue
    if bash -n "${ROOT_DIR}/${f}" 2>/dev/null; then
        ok "语法 ${f}"
    else
        bad "语法 ${f}"
    fi
done

# ---------- 4. 行尾 ----------
title '4/17 行尾必须为 LF'
for f in "${FILES[@]}"; do
    [[ -f "${ROOT_DIR}/${f}" ]] || continue
    if [[ "$(tr -cd '\r' < "${ROOT_DIR}/${f}" | wc -c | tr -d ' ')" -eq 0 ]]; then
        ok "LF ${f}"
    else
        bad "含 CRLF ${f}（会触发环境报 'bash\\r' 不存在）"
    fi
done

# ---------- 5. 版本号 ----------
title '5/17 版本号一致性'
# 版本规范：三段式 X.Y.Z，脚本不设预发布后缀。
EXPECT_VERSION=""
for f in "${FILES[@]}"; do
    [[ -f "${ROOT_DIR}/${f}" ]] || continue
    read -r header const <<<"$(read_versions "${ROOT_DIR}/${f}")"
    if [[ -z "$header" || -z "$const" ]]; then
        bad "${f} 无法读取版本号"
        continue
    fi
    if [[ "$header" != "$const" ]]; then
        bad "${f} 头部 ${header} ≠ 常量 ${const}"
        continue
    fi
    if [[ ! "$const" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
        bad "${f} 版本 '${const}' 格式非法（应为 X.Y.Z）"
        continue
    fi
    ok "${f} 版本一致：${const}"
    if [[ -z "$EXPECT_VERSION" ]]; then
        EXPECT_VERSION="$const"
    elif [[ "$EXPECT_VERSION" != "$const" ]]; then
        bad "两个脚本版本不一致：${EXPECT_VERSION} vs ${const}"
    fi
done

# 只动修改过的文件：带时间字段的文件被修改时，date 同步更新为修改完成时间。
# install.sh 与 mihomo.sh 是同步组（版本号必须一致），任一修改两份一起升版、一起改 date；
# config.yaml 不在同步组，只在它自身被修改时更新 date，这里只校验格式。
header_date() { awk '/^# date[[:space:]]*:/ { sub(/^# date[[:space:]]*:[[:space:]]*/, ""); print; exit }' "$1"; }
date_install="$(header_date "${ROOT_DIR}/install.sh")"
date_mihomo="$(header_date "${ROOT_DIR}/mihomo.sh")"
date_config="$(header_date "${ROOT_DIR}/config.yaml")"
# CHANGELOG 首个章节必须是当前版本，且日期与脚本 date 同日
changelog_head="$(awk '/^## \[/ { print; exit }' "${ROOT_DIR}/CHANGELOG.md")"
changelog_ver="$(printf '%s' "$changelog_head" | sed -E 's/^## \[([^]]+)\].*/\1/')"
changelog_date="$(printf '%s' "$changelog_head" | awk '{ print $NF }')"
# 合法日期校验（月天数/闰年/时分秒范围），不依赖 GNU date -d
valid_datetime() {
    awk -v d="$1" 'BEGIN {
        if (d !~ /^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}$/) exit 1
        split(d, p, /[- :]/)
        y=p[1]; mo=p[2]; da=p[3]
        if (mo < 1 || mo > 12 || p[4] > 23 || p[5] > 59 || p[6] > 59) exit 1
        dim[1]=31; dim[2]=((y%4==0 && y%100!=0) || y%400==0) ? 29 : 28
        dim[3]=31; dim[4]=30; dim[5]=31; dim[6]=30; dim[7]=31
        dim[8]=31; dim[9]=30; dim[10]=31; dim[11]=30; dim[12]=31
        exit !(da >= 1 && da <= dim[mo])
    }'
}
today_shanghai="$(TZ=UTC-8 date +%F 2>/dev/null || date +%F)"
if [[ "$date_install" == "$date_mihomo" ]] \
    && valid_datetime "$date_install" && valid_datetime "$date_config" \
    && [[ ! "${date_install:0:10}" > "$today_shanghai" ]] \
    && [[ "$changelog_ver" == "$EXPECT_VERSION" ]] \
    && [[ "$changelog_date" == "${date_install:0:10}" ]]; then
    ok "文件头 date 合法且与 CHANGELOG 当前版本一致：${date_install}"
else
    bad "文件头 date/CHANGELOG 异常（install.sh=${date_install} mihomo.sh=${date_mihomo} config.yaml=${date_config} CHANGELOG=${changelog_ver}/${changelog_date} 今天=${today_shanghai}）"
fi

# config.yaml 真实解析校验：有 python3+PyYAML 就解析并查关键字段；
# 没有时只查关键字段存在并明确警告跳过解析，不假绿。
config_keys='mixed-port external-controller external-ui tun dns proxies proxy-groups rules rule-providers'
if python3 -c 'import yaml' >/dev/null 2>&1; then
    if CONFIG_KEYS="$config_keys" python3 - "${ROOT_DIR}/config.yaml" <<'PYEOF'
import os, sys, yaml
cfg = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
assert isinstance(cfg, dict), "顶层不是映射"
for k in os.environ["CONFIG_KEYS"].split():
    assert k in cfg, f"缺少关键字段 {k}"
assert isinstance(cfg["mixed-port"], int)
assert isinstance(cfg["tun"], dict) and isinstance(cfg["dns"], dict)
assert isinstance(cfg["rules"], list) and cfg["rules"]
PYEOF
    then
        ok 'config.yaml YAML 解析与关键字段校验'
    else
        bad 'config.yaml YAML 解析或关键字段校验失败'
    fi
else
    config_missing=""
    for k in $config_keys; do
        grep -qE "^${k}:" "${ROOT_DIR}/config.yaml" || config_missing="${config_missing} ${k}"
    done
    if [[ -z "$config_missing" ]]; then
        warn '无 python3/PyYAML，config.yaml 只查关键字段、跳过 YAML 解析'
    else
        bad "config.yaml 缺少关键字段：${config_missing}"
    fi
fi

# ---------- 6. 固定 main 来源 ----------
title '6/17 固定 main 来源（无脚本通道）'
for f in "${FILES[@]}"; do
    [[ -f "${ROOT_DIR}/${f}" ]] || continue

    if grep -qE '^readonly REPO_URL="https://raw\.githubusercontent\.com/Abcd789JK/mihomo_scripts"$' "${ROOT_DIR}/${f}"; then
        ok "${f} 含仓库基础地址 REPO_URL"
    else
        bad "${f} 缺少 REPO_URL 基础地址"
    fi

    # 资源地址必须由固定 main 的 REPO_RAW 派生，且落在仓库根目录
    if grep -qE '^readonly REPO_RAW="\$\{REPO_URL\}/main"$' "${ROOT_DIR}/${f}"; then
        ok "${f} 资源根固定为 main 分支"
    else
        bad "${f} 资源根未固定为 main 分支"
    fi
    for a in "${ASSETS[@]}"; do
        if [[ "$a" == "config.yaml" ]] || [[ "$f" == "install.sh" ]]; then
            grep -Fq "\${REPO_RAW}/${a}" "${ROOT_DIR}/${f}" || bad "${f} 未引用根目录资源 ${a}"
        fi
    done
    if grep -qE '\$\{REPO_RAW\}/(mihomo|mihomo_beta)/' "${ROOT_DIR}/${f}"; then
        bad "${f} 资源地址仍指向 mihomo/ 或 mihomo_beta/ 子目录"
    else
        ok "${f} 资源地址无旧子目录"
    fi
done

# 两脚本不得再出现脚本通道机制与 channel.txt 依赖
readonly CHANNEL_TOKENS='RELEASE_CHANNEL|RELEASE_DEFAULT|RELEASE_FILE|valid_release_channel|release_channel_name|apply_release_channel|read_release_channel|save_release_channel|release_channel|channel\.txt|/beta/'
for f in "${FILES[@]}"; do
    [[ -f "${ROOT_DIR}/${f}" ]] || continue
    if grep -nE "$CHANNEL_TOKENS" "${ROOT_DIR}/${f}" >/dev/null 2>&1; then
        bad "${f} 仍存在脚本通道或 channel.txt 残留"
        grep -nE "$CHANNEL_TOKENS" "${ROOT_DIR}/${f}" | head -5
    else
        ok "${f} 无脚本通道与 channel.txt 残留"
    fi
done

# 自更新 API 固定取 main 分支提交
if grep -qE 'api\.github\.com/repos/\$\{repository\}/commits/main' "${ROOT_DIR}/mihomo.sh"; then
    ok 'mihomo.sh 自更新锁定 main 分支提交'
else
    bad 'mihomo.sh 自更新未锁定 main 分支提交'
fi

# ---------- 7. 内核通道保留 ----------
title '7/17 mihomo 内核通道 stable / alpha 保留'
for f in "${FILES[@]}"; do
    [[ -f "${ROOT_DIR}/${f}" ]] || continue
    if grep -q 'channel_name()' "${ROOT_DIR}/${f}"; then
        ok "${f} 保留内核通道显示函数"
    else
        bad "${f} 缺少内核通道显示函数"
    fi
    if grep -q 'fetch_alpha_version()' "${ROOT_DIR}/${f}"; then
        ok "${f} 保留 alpha 内核版本获取"
    else
        bad "${f} 缺少 alpha 内核版本获取"
    fi
    # install.sh 用参数正则校验内核通道；mihomo.sh 用菜单函数切换内核通道
    if [[ "$f" == "install.sh" ]]; then
        if grep -qE 'stable\|alpha' "${ROOT_DIR}/${f}"; then
            ok "${f} 保留 stable / alpha 内核通道校验"
        else
            bad "${f} 缺少 stable / alpha 内核通道校验"
        fi
    else
        if grep -q 'download_and_install()' "${ROOT_DIR}/${f}" \
            && grep -q 'download_and_install stable' "${ROOT_DIR}/${f}" \
            && grep -q 'download_and_install alpha' "${ROOT_DIR}/${f}"; then
            ok "${f} 保留 stable / alpha 内核通道切换"
        else
            bad "${f} 缺少 stable / alpha 内核通道切换"
        fi
    fi
done

# ---------- 8. 可执行位与 shellcheck ----------
title '8/17 可执行位 / shellcheck'
for f in "${FILES[@]}"; do
    [[ -f "${ROOT_DIR}/${f}" ]] || continue
    if [[ -x "${ROOT_DIR}/${f}" ]]; then
        ok "可执行 ${f}"
    else
        bad "不可执行 ${f}（git 文件模式应为 100755）"
    fi
done

if command -v shellcheck >/dev/null 2>&1; then
    # 两个脚本并行检查，结果仍按文件顺序汇报
    sc_pids=()
    for f in "${FILES[@]}"; do
        if [[ -f "${ROOT_DIR}/${f}" ]]; then
            shellcheck -S error -x "${ROOT_DIR}/${f}" >/dev/null 2>&1 &
            sc_pids+=("$!")
        else
            sc_pids+=(0)
        fi
    done
    for i in "${!FILES[@]}"; do
        f="${FILES[$i]}"
        [[ -f "${ROOT_DIR}/${f}" ]] || continue
        if wait "${sc_pids[$i]}"; then
            ok "shellcheck ${f}"
        else
            bad "shellcheck 报 error ${f}"
        fi
    done
else
    warn '未安装 shellcheck，跳过该检查（CI 中会执行）'
fi

# ---------- 9/17 OpenRC 日志转发 ----------
# supervise-daemon 不捕获子进程输出：服务文件不转发，OpenRC 下就不会有任何内核日志。
title '9/17 OpenRC 日志转发'
if grep -qE '^output_logger=' "${ROOT_DIR}/mihomo.openrc" \
    && grep -qE '^error_logger=' "${ROOT_DIR}/mihomo.openrc"; then
    ok 'mihomo.openrc 已把 stdout / stderr 转发到 syslog'
else
    bad 'mihomo.openrc 缺少 output_logger / error_logger（OpenRC 下将没有内核日志）'
fi

# ---------- 10/17 关键路径回归 ----------
# 对应 2.6.9 的修复项：非交互安装、配置缺失守卫、步骤数一致性、启动失败提示。
title '10/17 关键路径回归（非交互 / 配置缺失 / 步骤数 / 失败提示）'

# 取函数体：从 "函数名()" 行开始到列首 "}" 结束，用于与运行位置无关的比对与隔离执行。
fn_body() { # $1=文件 $2=函数名
    # 单行定义（name() { ...; }）只取该行，否则会把下一个函数也吞进来
    awk -v fn="$2" '
        index($0, fn "()") == 1 {
            f = 1; print
            if ($0 ~ /\}[[:space:]]*$/) exit
            next
        }
        f { print }
        f && /^}$/ { exit }
    ' "$1"
}

# STEP_TOTAL 必须等于 install_mihomo 内 step 调用次数，否则进度序号永远走不满。
step_total="$(awk -F= '/^readonly STEP_TOTAL=/ { gsub(/[^0-9]/, "", $2); print $2; exit }' "${ROOT_DIR}/install.sh")"
step_calls="$(awk '/^install_mihomo\(\)/ { f = 1 } f && /^[[:space:]]*step "/ { c++ } f && /^}$/ { f = 0 } END { print c + 0 }' "${ROOT_DIR}/install.sh")"
if [[ -n "$step_total" && "$step_total" == "$step_calls" ]]; then
    ok "STEP_TOTAL 与 step 调用次数一致（${step_calls}）"
else
    bad "STEP_TOTAL=${step_total:-?} 与 step 调用次数 ${step_calls} 不一致"
fi

# 非交互安装无法输入订阅：分支内必须是 ans="n"，否则 read 遇 EOF 会 exit 130 中断安装。
if grep -q 'ans="n"' <<<"$(grep -B3 '非交互环境，仅安装默认配置' "${ROOT_DIR}/install.sh")"; then
    ok '非交互安装默认只装默认配置（ans="n"）'
else
    bad '非交互安装仍可能进入订阅输入（未见 ans="n"）'
fi

# 配置缺失时不得走到 awk：count_providers 必须直接返回 0。
guard="[[ ! -f \"\$CONFIG_FILE\" ]]"
if grep -Fq -- "$guard" <<<"$(fn_body "${ROOT_DIR}/mihomo.sh" select_provider)" \
    && grep -Fq -- "$guard" <<<"$(fn_body "${ROOT_DIR}/mihomo.sh" delete_provider)"; then
    ok '修改 / 删除订阅前校验配置文件存在'
else
    bad '修改或删除订阅缺少配置文件存在性校验'
fi
# count_providers 依赖段头正则常量，抽函数时一并带上定义
cp_body="$(grep '^readonly RE_PROXY_PROVIDERS=' "${ROOT_DIR}/mihomo.sh")"$'\n'"$(fn_body "${ROOT_DIR}/mihomo.sh" count_providers)"
if [[ -z "$cp_body" ]]; then
    bad '未能提取 count_providers 函数体'
else
    tmp_dir="$(mktemp -d)"
    missing_rc=0
    missing_out="$(CONFIG_FILE="${tmp_dir}/absent.yaml" bash -c "${cp_body}"$'\n''printf "%s" "$(count_providers)"' 2>&1)" || missing_rc=$?
    if [[ "$missing_rc" -eq 0 && "$missing_out" == "0" ]]; then
        ok 'count_providers 对缺失文件返回 0（不报 awk 错误）'
    else
        bad "count_providers 处理缺失文件异常（rc=${missing_rc}，输出：${missing_out}）"
    fi
    {
        printf 'proxy-providers:\n'
        printf '  provider_01:\n    type: http\n'
        printf '  provider_02:\n    type: http\n'
        printf 'proxy-groups:\n  - name: x\n'
    } >"${tmp_dir}/ok.yaml"
    present_out="$(CONFIG_FILE="${tmp_dir}/ok.yaml" bash -c "${cp_body}"$'\n''printf "%s" "$(count_providers)"' 2>&1)" || true
    if [[ "$present_out" == "2" ]]; then
        ok 'count_providers 正常配置仍统计为 2'
    else
        bad "count_providers 对正常配置统计错误（输出：${present_out}）"
    fi
    rm -rf -- "$tmp_dir"

    # 边界：显式传入存在文件时以入参为准，不被默认值覆盖。
    tmp_dir="$(mktemp -d)"
    printf 'proxy-providers:\n  provider_01:\n    type: http\n' >"${tmp_dir}/one.yaml"
    arg_out="$(CONFIG_FILE="${tmp_dir}/absent.yaml" bash -c "${cp_body}"$'\n''printf "%s" "$(count_providers "$1")"' _ "${tmp_dir}/one.yaml" 2>&1)" || true
    if [[ "$arg_out" == "1" ]]; then
        ok 'count_providers 优先使用传入文件参数'
    else
        bad "count_providers 未按传入文件统计（输出：${arg_out}）"
    fi
    rm -rf -- "$tmp_dir"
fi

# 启动失败提示必须按 init 系统给出：journalctl 只允许出现在 log_view_cmd 定义里。
for f in "${FILES[@]}"; do
    [[ -f "${ROOT_DIR}/${f}" ]] || continue
    hits="$(grep -c 'journalctl -u mihomo -n 50' "${ROOT_DIR}/${f}" || true)"
    if [[ "$hits" == "1" ]] && grep -q 'journalctl -u mihomo -n 50' <<<"$(fn_body "${ROOT_DIR}/${f}" log_view_cmd)"; then
        ok "${f} 的 journalctl 提示只出现在 log_view_cmd"
    else
        bad "${f} 仍有硬编码 journalctl 提示（出现 ${hits} 次）"
    fi
done
if grep -q 'systemctl restart mihomo' <<<"$(grep -v '^[[:space:]]*#' "${ROOT_DIR}/install.sh")"; then
    bad 'install.sh 仍提示 systemctl restart mihomo（OpenRC 下无效）'
else
    ok 'install.sh 未硬编码 systemctl 重启命令'
fi

# log_view_cmd 是共享函数：两份脚本必须完全一致，且按 init 系统返回不同命令。
lv_install="$(fn_body "${ROOT_DIR}/install.sh" log_view_cmd)"
lv_mihomo="$(fn_body "${ROOT_DIR}/mihomo.sh" log_view_cmd)"
if [[ -n "$lv_install" && "$lv_install" == "$lv_mihomo" ]]; then
    ok 'log_view_cmd 两份脚本一致'
else
    bad 'log_view_cmd 两份脚本不一致'
fi
ac_install="$(fn_body "${ROOT_DIR}/install.sh" apply_config)"
ac_mihomo="$(fn_body "${ROOT_DIR}/mihomo.sh" apply_config)"
if [[ -n "$ac_install" && "$ac_install" == "$ac_mihomo" ]]; then
    ok 'apply_config 两份脚本一致'
else
    bad 'apply_config 两份脚本不一致'
fi
if [[ -n "$lv_mihomo" ]]; then
    openrc_cmd="$(init_sys=openrc bash -c "${lv_mihomo}"$'\n''log_view_cmd' 2>&1)" || true
    systemd_cmd="$(init_sys=systemd bash -c "${lv_mihomo}"$'\n''log_view_cmd' 2>&1)" || true
    if [[ "$openrc_cmd" == 'logread | grep -i mihomo' && "$systemd_cmd" == 'journalctl -u mihomo -n 50' ]]; then
        ok 'log_view_cmd 按 init 系统返回对应命令'
    else
        bad "log_view_cmd 返回值异常（openrc=${openrc_cmd}，systemd=${systemd_cmd}）"
    fi
fi

# Issue 模板的日志说明必须与 2.6.8 起的 syslog 方案一致。
if grep -q '/var/log/mihomo.log' "${ROOT_DIR}/.github/ISSUE_TEMPLATE/bug_report.yml"; then
    bad 'Issue 模板仍指向已不再写入的 /var/log/mihomo.log'
else
    ok 'Issue 模板日志说明与 syslog 方案一致'
fi

# ---------- 11/17 修复回归（2.6.12 的 A/B 修复，别改回去） ----------
title '11/17 修复回归（2.6.12 的 A/B 修复）'

# 共用函数必须两份一致。白名单（预期差异）：
# main 入口职责不同；setup_colors 管理脚本多亮青色；detect_network_info
# 管理脚本多 IPv6；backup_config 安装器受 keep_existing 控制。
# fn_names 只锚定行首「函数名()」：带行尾注释与单行定义都必须算进来，
# 旧正则要求独占行尾，曾漏掉约一半共用函数（ensure_controller_secret 等）。
fn_names() { grep -oE '^[a-z_0-9]+\(\)' "$1" | sed 's/()$//' | sort -u; }
shared_names="$(comm -12 <(fn_names "${ROOT_DIR}/install.sh") <(fn_names "${ROOT_DIR}/mihomo.sh"))"
shared_total="$(printf '%s\n' "$shared_names" | grep -c .)"
sync_bad=0
compared=0
whitelisted=0
for fn in $shared_names; do
    case "$fn" in
        main|setup_colors|detect_network_info|backup_config)
            whitelisted=$((whitelisted + 1))
            continue
            ;;
    esac
    compared=$((compared + 1))
    if [[ "$(fn_body "${ROOT_DIR}/install.sh" "$fn")" != "$(fn_body "${ROOT_DIR}/mihomo.sh" "$fn")" ]]; then
        bad "共用函数 ${fn} 两份不一致"
        sync_bad=1
    fi
done
(( sync_bad == 0 )) && ok "共用函数两份一致（白名单外比对 ${compared} 个）"
if (( compared + whitelisted == shared_total )); then
    ok "共用函数比对计数完整（共 ${shared_total} 个，白名单 ${whitelisted} 个）"
else
    bad "共用函数比对计数不完整（共 ${shared_total}，比对 ${compared}，白名单 ${whitelisted}）"
fi
# 常量/全局初值/trap 同步：同名项两份必须一致（独有项不比，如 WEBUI_URL
# 只在安装器、LEGACY_* 只在管理脚本）。注释差异不算，剥掉行尾注释比值。
const_lines() { # $1=文件：输出 名称=值（readonly 与列首全局赋值）
    awk '
        /^readonly [A-Z_]+=/ || /^[a-z_]+=/ {
            line = $0
            sub(/[[:space:]]+#.*$/, "", line)
            sub(/^readonly /, "", line)
            print line
        }' "$1" | sort -u
}
const_bad=0
while IFS= read -r entry; do
    cname="${entry%%=*}"
    ival="$(grep -E "^${cname}=" <<<"$(const_lines "${ROOT_DIR}/install.sh")" || true)"
    mval="$(grep -E "^${cname}=" <<<"$(const_lines "${ROOT_DIR}/mihomo.sh")" || true)"
    if [[ -n "$ival" && -n "$mval" && "$ival" != "$mval" ]]; then
        # SCRIPT_NAME 两份本就不同（安装脚本/管理脚本）
        [[ "$cname" == "SCRIPT_NAME" ]] && continue
        bad "常量/全局 ${cname} 两份不一致（${ival} vs ${mval}）"
        const_bad=1
    fi
done <<<"$(const_lines "${ROOT_DIR}/install.sh")"
(( const_bad == 0 )) && ok '同名常量与全局初值两份一致'
if [[ "$(grep '^trap ' "${ROOT_DIR}/install.sh")" == "$(grep '^trap ' "${ROOT_DIR}/mihomo.sh")" ]]; then
    ok 'trap 行两份一致'
else
    bad 'trap 行两份不一致'
fi

# 防正则退回：带行尾注释与单行定义的代表函数必须在同名清单里
for fn in command_exists ensure_controller_secret download_file service_do; do
    if grep -qx "$fn" <<<"$shared_names"; then
        ok "同步检查覆盖 ${fn}"
    else
        bad "同步检查漏掉 ${fn}（fn_names 正则可能退回旧写法）"
    fi
done

# A7：段头正则必须允许行尾注释，旧写法不许回来；且只许在 RE_PROXY_PROVIDERS
# 常量定义处出现一次，各函数再抄字面量就是收敛被破坏。
if grep -qF 'proxy-providers:[[:space:]]*$' "${ROOT_DIR}/install.sh" "${ROOT_DIR}/mihomo.sh"; then
    bad '段头正则退回旧写法（不认行尾注释）'
else
    ok '段头正则允许行尾注释'
fi
for f in "${FILES[@]}"; do
    re_count="$(grep -cF 'proxy-providers:[' "${ROOT_DIR}/${f}")"
    if [[ "$re_count" -eq 1 ]]; then
        ok "${f} 段头正则只在常量定义处出现"
    else
        bad "${f} 段头正则字面量出现 ${re_count} 次（应只有常量定义 1 次）"
    fi
done

# A6：BusyBox wget 不认 --max-redirect。
if grep -q -- '--max-redirect' <<<"$(grep -h -vE '^[[:space:]]*#' "${ROOT_DIR}/install.sh" "${ROOT_DIR}/mihomo.sh")"; then
    bad 'http_redirect 又用了 --max-redirect（BusyBox wget 不认）'
else
    ok 'http_redirect 不用 --max-redirect'
fi

# A3：wait_active 必须连续多次 active 才算成功。
if grep -q 'ok >= need' <<<"$(fn_body "${ROOT_DIR}/mihomo.sh" wait_active)"; then
    ok 'wait_active 连续多次 active 才算成功'
else
    bad 'wait_active 退回"看到一次 active 就算成功"'
fi

# ---------- 12/17 修复回归（2.6.14：锁 / sysctl / 密钥 / 版本 / 面板地址） ----------
# 抽取真实函数体在临时目录里跑，不需要 root/网络，CI 可直接执行。
title '12/17 修复回归（2.6.14）'
tmp_dir="$(mktemp -d)"
harness="${tmp_dir}/harness.sh"
{
    printf '%s\n' 'log_info() { :; }' 'log_warn() { :; }' 'log_error() { :; }' 'log_success() { :; }'
    printf '%s\n' 'die() { printf "DIE:%s\n" "$*" >&2; exit 1; }'
    printf '%s\n' 'detect_network_info() { :; }'
    printf '%s\n' 'tmp_files=()' 'lock_held_dir=""' 'controller_secret=""' 'ipv4=""'
    printf 'ROOT_DIR=%q\n' "$tmp_dir"
    fn_body "${ROOT_DIR}/mihomo.sh" clean_legacy_sysctl
    fn_body "${ROOT_DIR}/mihomo.sh" escape_yaml_dq
    fn_body "${ROOT_DIR}/mihomo.sh" read_controller_secret
    fn_body "${ROOT_DIR}/mihomo.sh" ensure_controller_secret
    fn_body "${ROOT_DIR}/mihomo.sh" is_semver
    fn_body "${ROOT_DIR}/mihomo.sh" compare_semver
    fn_body "${ROOT_DIR}/mihomo.sh" version_update_decision
    fn_body "${ROOT_DIR}/mihomo.sh" controller_parts
    fn_body "${ROOT_DIR}/mihomo.sh" panel_url
    fn_body "${ROOT_DIR}/mihomo.sh" cleanup
    # 锁路径改到临时目录：CI 非 root 写不了 /run/mihomo-scripts
    fn_body "${ROOT_DIR}/mihomo.sh" acquire_lock | sed "s|/run/mihomo-scripts|${tmp_dir}/lockhome|g"
} >"$harness"

# 旧 sysctl 清理三种情况：只有两行 / 带用户行 / 带行尾注释
run_clean() { bash -c 'source "$1"; clean_legacy_sysctl "$2"' _ "$harness" "$1"; }
printf 'net.ipv4.ip_forward=1\nnet.ipv6.conf.all.forwarding=1\n' >"${tmp_dir}/legacy1.conf"
if run_clean "${tmp_dir}/legacy1.conf" && [[ ! -e "${tmp_dir}/legacy1.conf" ]]; then
    ok '旧 sysctl 只有脚本两行时能删文件'
else
    bad '旧 sysctl 只有脚本两行时未删文件'
fi
printf 'net.core.somaxconn=1024\nnet.ipv4.ip_forward=1\nnet.ipv6.conf.all.forwarding=1 # 转发\n' >"${tmp_dir}/legacy2.conf"
if run_clean "${tmp_dir}/legacy2.conf" \
    && grep -q 'net.core.somaxconn=1024' "${tmp_dir}/legacy2.conf" \
    && ! grep -q 'ip_forward' "${tmp_dir}/legacy2.conf"; then
    ok '旧 sysctl 带用户行时只删脚本两行'
else
    bad '旧 sysctl 带用户行时清理结果异常'
fi
printf 'net.ipv4.ip_forward=1 # 备注\n' >"${tmp_dir}/legacy3.conf"
if run_clean "${tmp_dir}/legacy3.conf" && [[ ! -e "${tmp_dir}/legacy3.conf" ]]; then
    ok '旧 sysctl 行尾注释写法能删'
else
    bad '旧 sysctl 行尾注释写法未删'
fi

# 面板密钥 YAML 引号往返：单引号 / 单引号转义 / 双引号转义 / 沿用写回
read_secret() { bash -c 'source "$1"; read_controller_secret "$2"' _ "$harness" "$1"; }
printf "secret: 'a\"b'\n" >"${tmp_dir}/cfg1.yaml"
if [[ "$(read_secret "${tmp_dir}/cfg1.yaml")" == 'a"b' ]]; then ok '单引号密钥按 YAML 规则读回'; else bad '单引号密钥读回异常'; fi
printf "secret: 'it''s'\n" >"${tmp_dir}/cfg2.yaml"
if [[ "$(read_secret "${tmp_dir}/cfg2.yaml")" == "it's" ]]; then ok '单引号双写转义读回'; else bad '单引号双写转义读回异常'; fi
printf '%s\n' 'secret: "a\\b\"c"' >"${tmp_dir}/cfg3.yaml"
if [[ "$(read_secret "${tmp_dir}/cfg3.yaml")" == 'a\b"c' ]]; then ok '双引号转义密钥读回'; else bad '双引号转义密钥读回异常'; fi
printf 'external-controller: 0.0.0.0:9090\n' >"${tmp_dir}/cfg4.yaml"
bash -c 'source "$1"; ensure_controller_secret "$2" "$3" >/dev/null' _ "$harness" "${tmp_dir}/cfg4.yaml" 'a"b\c'
if [[ "$(read_secret "${tmp_dir}/cfg4.yaml")" == 'a"b\c' ]]; then ok '沿用含引号反斜杠的旧密钥写回后读回一致'; else bad '沿用旧密钥写回后读回不一致'; fi

# 版本更新决策：前导 v / 构建号 / 非三段式 / alpha
decide() { bash -c 'source "$1"; version_update_decision "$2" "$3" "$4"' _ "$harness" "$1" "$2" "$3"; }
decide_bad=0
while read -r cur lat ch expect; do
    [[ "$(decide "$cur" "$lat" "$ch")" == "$expect" ]] || decide_bad=1
done <<'CASES'
v1.19.35 1.19.34 stable block
1.19.35+build 1.19.36 stable upgrade
1.19.35 v1.19.35 stable same
1.19 1.19.36 stable unknown
1.19.35 1.19 stable unknown
alpha-abc alpha-def alpha different
alpha-abc alpha-abc alpha same
CASES
if (( decide_bad == 0 )); then ok '版本更新决策（含非标准版本中止）'; else bad '版本更新决策异常'; fi

# 面板地址：IPv6 方括号 / 行尾注释 / 带引号通配地址
panel() { CONFIG_FILE="$1" bash -c 'source "$1"; ipv4="192.0.2.5"; panel_url' _ "$harness"; }
printf 'external-controller: [::1]:9090\n' >"${tmp_dir}/cfg5.yaml"
if [[ "$(panel "${tmp_dir}/cfg5.yaml")" == 'http://[::1]:9090/ui' ]]; then ok 'IPv6 面板地址带方括号'; else bad 'IPv6 面板地址异常'; fi
printf 'external-controller: 127.0.0.1:9090 # 本机\n' >"${tmp_dir}/cfg6.yaml"
if [[ "$(panel "${tmp_dir}/cfg6.yaml")" == 'http://127.0.0.1:9090/ui' ]]; then ok '面板地址忽略行尾注释'; else bad '面板地址行尾注释处理异常'; fi
printf 'external-controller: "0.0.0.0:9091" # 面板\n' >"${tmp_dir}/cfg7.yaml"
if [[ "$(panel "${tmp_dir}/cfg7.yaml")" == 'http://192.0.2.5:9091/ui' ]]; then ok '带引号通配面板地址解析'; else bad '带引号通配面板地址解析异常'; fi

# 运行锁（flock 模式）：互斥 / 伪造环境变量 / 符号链接预埋
lockhome="${tmp_dir}/lockhome"
if command -v flock >/dev/null 2>&1; then
    rm -rf "$lockhome"
    MH_LOCK_HELD=1 bash -c 'source "$1"; acquire_lock; sleep 2' _ "$harness" &
    holder=$!
    sleep 1
    if kill -0 "$holder" 2>/dev/null; then
        ok '无真实锁时伪造 MH_LOCK_HELD 按未持锁正常抢锁'
    else
        bad '持锁进程提前退出'
    fi
    if bash -c 'source "$1"; acquire_lock' _ "$harness" 2>/dev/null; then
        bad '第二个实例未被运行锁拒绝'
    else
        ok '第二个实例被运行锁拒绝'
    fi
    if MH_LOCK_HELD=1 bash -c 'source "$1"; acquire_lock' _ "$harness" 2>/dev/null; then
        bad '伪造 MH_LOCK_HELD 绕过了运行锁'
    else
        ok '伪造 MH_LOCK_HELD 不能绕过运行锁'
    fi
    wait "$holder" || true

    rm -rf "$lockhome"
    mkdir -p "$lockhome"
    printf 'important\n' >"${tmp_dir}/target.txt"
    ln -s "${tmp_dir}/target.txt" "${lockhome}/lock"
    if bash -c 'source "$1"; acquire_lock' _ "$harness" 2>/dev/null; then
        bad '锁文件为符号链接时未拒绝'
    elif [[ "$(cat "${tmp_dir}/target.txt")" == 'important' ]]; then
        ok '锁文件符号链接被拒绝且目标未被截断'
    else
        bad '锁文件符号链接截断了目标文件'
    fi
    rm -rf "$lockhome"
else
    warn '无 flock，跳过 flock 模式锁测试'
fi

# 运行锁（目录锁模式）：PATH 里不放 flock，强制走 mkdir 退化路径
stubbin="${tmp_dir}/stubbin"
mkdir -p "$stubbin"
for t in mkdir chmod rm rmdir cat readlink; do
    ln -s "$(command -v "$t")" "${stubbin}/${t}"
done
bash_bin="$(command -v bash)"
cat >"${tmp_dir}/lock_child.sh" <<'EOS'
source "$HARNESS"
acquire_lock
cleanup
EOS
cat >"${tmp_dir}/lock_outer.sh" <<'EOS'
source "$HARNESS"
tmp_files=("$TMPFILE")
acquire_lock
# 子进程借用父进程的锁：退出后锁目录必须还在
PATH="$STUBBIN" "$BASH_BIN" "$CHILD" || exit 1
[[ -d "$LOCKHOME/lock.d" ]] || exit 1
cleanup
[[ ! -e "$LOCKHOME/lock.d" && ! -e "$TMPFILE" ]]
EOS
cat >"${tmp_dir}/lock_exec_outer.sh" <<'EOS'
source "$HARNESS"
acquire_lock
exec "$BASH_BIN" "$CHILD"
EOS
printf 'x\n' >"${tmp_dir}/tmpfile1"
rm -rf "$lockhome"
if env -u MH_LOCK_HELD -u MH_LOCK_DIR_HELD PATH="$stubbin" \
    HARNESS="$harness" STUBBIN="$stubbin" BASH_BIN="$bash_bin" \
    CHILD="${tmp_dir}/lock_child.sh" LOCKHOME="$lockhome" TMPFILE="${tmp_dir}/tmpfile1" \
    "$bash_bin" "${tmp_dir}/lock_outer.sh"; then
    ok '目录锁：子进程借用不误删，cleanup 清临时文件与锁目录'
else
    bad '目录锁借用/cleanup 异常'
fi
rm -rf "$lockhome"
if env -u MH_LOCK_HELD -u MH_LOCK_DIR_HELD PATH="$stubbin" \
    HARNESS="$harness" BASH_BIN="$bash_bin" CHILD="${tmp_dir}/lock_child.sh" \
    "$bash_bin" "${tmp_dir}/lock_exec_outer.sh" \
    && [[ ! -e "${lockhome}/lock.d" ]]; then
    ok '目录锁 exec 接管后退出不留锁目录'
else
    bad '目录锁 exec 接管异常'
fi
rm -rf -- "$tmp_dir"


# ---------- 13/17 修复回归（2.6.15：确认输入 / 编号 / 下载移动 / 备份 / 架构） ----------
title '13/17 修复回归（2.6.15）'
tmp13="$(mktemp -d)"
harness13="${tmp13}/harness.sh"
{
    printf '%s\n' 'log_info() { :; }' 'log_warn() { :; }' 'log_error() { printf "ERR:%s\n" "$*" >&2; }' 'log_success() { :; }' 'log_debug() { :; }'
    printf '%s\n' 'COLOR_CYAN=""' 'COLOR_RESET=""' 'tmp_files=()' 'MIRRORS=()' 'url_prefix=""' 'use_cdn=false' 'resolved_url=""' 'race_winner=-1' 'source_decided=0' 'source_decided_at=-600' 'keep_existing=1' 'active_job_pids=()'
    printf 'ROOT_DIR=%q\n' "$tmp13"
    printf 'CONFIG_FILE=%q\n' "${tmp13}/config.yaml"
    fn_body "${ROOT_DIR}/mihomo.sh" read_input
    fn_body "${ROOT_DIR}/mihomo.sh" confirm
    fn_body "${ROOT_DIR}/mihomo.sh" provider_num_valid
    fn_body "${ROOT_DIR}/mihomo.sh" atomic_install
    fn_body "${ROOT_DIR}/mihomo.sh" backup_config
    fn_body "${ROOT_DIR}/mihomo.sh" valid_download
    fn_body "${ROOT_DIR}/mihomo.sh" download_file
    fn_body "${ROOT_DIR}/mihomo.sh" detect_arch
    fn_body "${ROOT_DIR}/mihomo.sh" binary_asset_candidates
} >"$harness13"

# confirm 精确匹配：y/yes/Y/YES/回车取默认 为是；yeah/yolo/n/空(默认n) 为否
confirm_case() { # $1=输入 $2=默认 $3=期望(0/1)
    local got=0
    printf '%s\n' "$1" | bash -c 'source "$1"; confirm "继续？" "$2"' _ "$harness13" "$2" >/dev/null 2>&1 || got=$?
    [[ "$got" -eq "$3" ]]
}
confirm_bad=0
confirm_case y n 0 || confirm_bad=1
confirm_case yes n 0 || confirm_bad=1
confirm_case Y n 0 || confirm_bad=1
confirm_case YES n 0 || confirm_bad=1
confirm_case ' y ' n 0 || confirm_bad=1
confirm_case '' y 0 || confirm_bad=1
confirm_case yeah n 1 || confirm_bad=1
confirm_case yolo n 1 || confirm_bad=1
confirm_case n y 1 || confirm_bad=1
confirm_case '' n 1 || confirm_bad=1
if (( confirm_bad == 0 )); then ok 'confirm 只接受精确 y/yes'; else bad 'confirm 判定异常'; fi

# 订阅编号校验：纯数字且不超长，超长不溢出
num_case() { bash -c 'source "$1"; provider_num_valid "$2"' _ "$harness13" "$1"; }
num_bad=0
num_case 01 || num_bad=1
num_case 123456 || num_bad=1
num_case 1234567 && num_bad=1
num_case 99999999999999999999 && num_bad=1
num_case 1a && num_bad=1
num_case '' && num_bad=1
if (( num_bad == 0 )); then ok '订阅编号长度校验（超长不溢出）'; else bad '订阅编号校验异常'; fi

# download_file 移动失败返回非 0：目标在不存在的目录下，mv 必失败
dl_out="$(bash -c '
    source "$1"
    resolve_url() { resolved_url="$1"; }
    fetch_to() { printf "data" >"$2"; }
    download_file "https://example.invalid/x" "$2/no-such-dir/x" "测试文件"
' _ "$harness13" "$tmp13" 2>&1)" && dl_rc=0 || dl_rc=$?
if [[ "$dl_rc" -ne 0 ]]; then ok 'download_file 移动失败返回非 0'; else bad "download_file 移动失败仍返回成功：${dl_out}"; fi
# download_file 正常路径仍成功
if bash -c '
    source "$1"
    resolve_url() { resolved_url="$1"; }
    fetch_to() { printf "data" >"$2"; }
    download_file "https://example.invalid/x" "$2/dl.bin" "测试文件"
' _ "$harness13" "$tmp13" >/dev/null 2>&1 && [[ "$(cat "${tmp13}/dl.bin")" == "data" ]]; then
    ok 'download_file 正常下载落盘'
else
    bad 'download_file 正常路径异常'
fi

# backup_config 原子备份：成功时 .bak 内容一致且权限 600；
# 源配置不可读导致复制失败时，旧 .bak 保持完整
printf 'old-backup\n' >"${tmp13}/config.yaml.bak"
printf 'current-config\n' >"${tmp13}/config.yaml"
if bash -c 'source "$1"; backup_config >/dev/null' _ "$harness13" \
    && [[ "$(cat "${tmp13}/config.yaml.bak")" == "current-config" ]]; then
    ok 'backup_config 备份内容一致'
else
    bad 'backup_config 备份异常'
fi
printf 'previous-backup\n' >"${tmp13}/config.yaml.bak"
# 注入原子替换失败（模拟磁盘满/权限异常）：backup_config 必须报失败且旧备份完好
if bash -c 'source "$1"; atomic_install() { return 1; }; backup_config >/dev/null 2>&1' _ "$harness13"; then
    bad 'backup_config 替换失败时仍报成功'
elif [[ "$(cat "${tmp13}/config.yaml.bak")" == "previous-backup" ]]; then
    ok 'backup_config 失败时旧备份完好'
else
    bad 'backup_config 失败时旧备份被破坏'
fi
# atomic_install 本身：目标目录不存在时失败且不留临时文件
if bash -c 'source "$1"; atomic_install "$2/config.yaml" "$2/no-such-dir/x.bak" 600' _ "$harness13" "$tmp13" 2>/dev/null; then
    bad 'atomic_install 目标目录不存在时仍报成功'
else
    ok 'atomic_install 失败不留残片'
fi

# detect_arch 映射与资产候选（uname 用 stub 注入各架构）
arch_case() { # $1=uname输出 $2=期望arch $3=期望首个候选资产(通道stable,版本1.0.0)
    local out
    out="$(UNAME_OUT="$1" bash -c '
        source "$1"
        uname() { printf "%s\n" "$UNAME_OUT"; }
        log_error() { :; }
        detect_arch || exit 1
        channel=stable; version=1.0.0
        printf "%s %s\n" "$arch" "$(binary_asset_candidates | head -n 1)"
    ' _ "$harness13")" || return 1
    [[ "$out" == "$2 $3" ]]
}
arch_bad=0
arch_case x86_64 amd64 mihomo-linux-amd64-compatible-v1.0.0 || arch_bad=1
arch_case aarch64 arm64 mihomo-linux-arm64-v1.0.0 || arch_bad=1
arch_case armv7l armv7 mihomo-linux-armv7-v1.0.0 || arch_bad=1
arch_case armv8l armv7 mihomo-linux-armv7-v1.0.0 || arch_bad=1
arch_case i686 386 mihomo-linux-386-v1.0.0 || arch_bad=1
arch_case s390x s390x mihomo-linux-s390x-v1.0.0 || arch_bad=1
if UNAME_OUT=riscv64 bash -c 'source "$1"; uname() { printf "%s\n" "$UNAME_OUT"; }; log_error() { :; }; detect_arch' _ "$harness13" 2>/dev/null; then
    arch_bad=1
fi
if (( arch_bad == 0 )); then ok 'detect_arch 架构映射与资产候选'; else bad 'detect_arch 架构映射异常'; fi
rm -rf -- "$tmp13"

# C3/C4/C5 防御（2.6.16）：accept_ra、network-online、规则文件走代理下载。
if grep -qF 'net.ipv6.conf.all.accept_ra=2' "${ROOT_DIR}/install.sh" \
    && grep -qF 'net.ipv6.conf.default.accept_ra=2' "${ROOT_DIR}/install.sh"; then
    ok 'IPv6 转发同时设置 accept_ra=2'
else
    bad 'check_ip_forward 缺 accept_ra=2（SLAAC 机器重启丢 IPv6 地址）'
fi
if grep -qF 'Wants=network-online.target' "${ROOT_DIR}/mihomo.service" \
    && grep -qE '^After=.*network-online\.target' "${ROOT_DIR}/mihomo.service"; then
    ok 'systemd 服务等待 network-online'
else
    bad 'mihomo.service 未等待 network-online.target'
fi
if grep -qE '^\s*ip: &ip \{.*proxy: 默认\}' "${ROOT_DIR}/config.yaml" \
    && grep -qE '^\s*domain: &domain \{.*proxy: 默认\}' "${ROOT_DIR}/config.yaml"; then
    ok 'rule-providers 经默认组下载'
else
    bad 'config.yaml 规则锚点缺 proxy: 默认'
fi

# ---------- 14/17 性能回归（并行竞速探测 / 选源复用 / 镜像并行测速） ----------
title '14/17 性能回归（并行探测与选源复用）'
tmp14="$(mktemp -d)"
harness14="${tmp14}/harness.sh"
{
    printf '%s\n' 'log_info() { :; }' 'log_warn() { :; }' 'log_error() { :; }' 'log_success() { :; }' 'log_debug() { :; }'
    printf '%s\n' 'MIRRORS=("https://m1" "https://m2")' 'PROBE_TARGETS=("https://t1" "https://t2" "https://t3")'
    printf '%s\n' 'use_cdn=false' 'url_prefix=""' 'resolved_url=""' 'race_winner=-1' 'source_decided=0' 'source_decided_at=-600' 'tmp_files=()' 'active_job_pids=()'
    fn_body "${ROOT_DIR}/mihomo.sh" stop_job_tree
    fn_body "${ROOT_DIR}/mihomo.sh" race_probe
    fn_body "${ROOT_DIR}/mihomo.sh" check_network
    fn_body "${ROOT_DIR}/mihomo.sh" resolve_url
    fn_body "${ROOT_DIR}/mihomo.sh" pick_fastest_source
    fn_body "${ROOT_DIR}/mihomo.sh" valid_download
    fn_body "${ROOT_DIR}/mihomo.sh" download_file
} >"$harness14"
perf_out="$(bash -c '
    source "$1"
    tmp="$2"
    now_ms() { if [[ -n "${EPOCHREALTIME:-}" ]]; then awk -v t="$EPOCHREALTIME" "BEGIN { printf \"%d\", t * 1000 }"; else local n; n=$(date +%s%N 2>/dev/null); case "$n" in *[!0-9]*|"") printf %s "" ;; *) printf "%s" $((n / 1000000)) ;; esac; fi; }
    # check_network：前两个目标慢失败、第三个快成功，竞速应只等快者
    probe_url() { case "$1" in *t3*) sleep 0.1 ;; *) sleep 0.8; return 1 ;; esac; }
    s=$(now_ms); check_network; e=$(now_ms)
    printf "check_ms=%s check_cdn=%s\n" $((e - s)) "$use_cdn"
    # resolve_url：直连与 m1 慢失败、m2 快成功
    probe_url() { printf "%s\n" "$1" >>"$tmp/probes"; case "$1" in *m2*) sleep 0.1 ;; *) sleep 0.8; return 1 ;; esac; }
    fetch_to() { printf data >"$2"; }
    use_cdn=false; url_prefix=""; source_decided=0
    s=$(now_ms); resolve_url "https://example.com/x" probe_url; e=$(now_ms)
    printf "resolve_ms=%s resolved=%s prefix=%s\n" $((e - s)) "$resolved_url" "$url_prefix"
    # 首次下载验证选源后，第二次下载不得再探测
    download_file "https://example.com/x" "$tmp/a" test probe_url
    probes_before=$(wc -l <"$tmp/probes")
    download_file "https://example.com/y" "$tmp/b" test probe_url
    probes_after=$(wc -l <"$tmp/probes")
    printf "probes_before=%s probes_after=%s decided=%s content=%s\n" \
        "$probes_before" "$probes_after" "$source_decided" "$(cat "$tmp/b")"
    # pick_fastest_source：直连慢、镜像同条件顺序测速（公平比较）
    measure_speed() { sleep 0.4; case "$1" in https://m1/*) printf 900 ;; https://m2/*) printf 800 ;; *) printf 100 ;; esac; }
    use_cdn=false; url_prefix=""; source_decided=0
    s=$(now_ms); pick_fastest_source "https://example.com/big"; e=$(now_ms)
    printf "pick_ms=%s pick_prefix=%s pick_decided=%s\n" $((e - s)) "$url_prefix" "$source_decided"
    # 已验证源失效时 download_file 换备用源并更新结论
    fetch_to() { case "$1" in https://m1/*) return 1 ;; *) printf data >"$2" ;; esac; }
    download_file "https://example.com/z" "$tmp/c" test probe_url
    printf "fallback_prefix=%s fallback_cdn=%s fallback_content=%s\n" \
        "${url_prefix:-none}" "$use_cdn" "$(cat "$tmp/c")"
' _ "$harness14" "$tmp14" 2>/dev/null)" || perf_out=""
perf_get() { printf '%s\n' "$perf_out" | tr ' ' '\n' | sed -n "s/^$1=//p" | head -n 1; }
check_ms="$(perf_get check_ms)"
if { [[ -z "$check_ms" ]] || { [[ "$check_ms" =~ ^[0-9]+$ ]] && (( check_ms < 600 )); }; } \
    && [[ "$(perf_get check_cdn)" == "false" ]]; then
    ok "check_network 并行竞速（${check_ms}ms，串行需约 1700ms）"
else
    bad "check_network 竞速异常（输出：${perf_out}）"
fi
resolve_ms="$(perf_get resolve_ms)"
if { [[ -z "$resolve_ms" ]] || { [[ "$resolve_ms" =~ ^[0-9]+$ ]] && (( resolve_ms < 600 )); }; } \
    && [[ "$(perf_get resolved)" == "https://m2/https://example.com/x" ]]; then
    ok "resolve_url 并行竞速选最快源（${resolve_ms}ms，串行需约 1700ms）"
else
    bad "resolve_url 竞速异常（输出：${perf_out}）"
fi
if [[ "$(perf_get probes_before)" == "$(perf_get probes_after)" ]] \
    && [[ "$(perf_get decided)" == "1" && "$(perf_get content)" == "data" ]]; then
    ok '选源验证后后续下载不再重复探测'
else
    bad "选源复用异常（输出：${perf_out}）"
fi
pick_ms="$(perf_get pick_ms)"
if [[ "$(perf_get pick_prefix)" == "https://m1" && "$(perf_get pick_decided)" == "1" ]] \
    && { [[ -z "$pick_ms" ]] || { [[ "$pick_ms" =~ ^[0-9]+$ ]] && (( pick_ms < 3000 )); }; }; then
    ok "镜像同条件顺序测速选源（${pick_ms:-无计时}ms）"
else
    bad "镜像测速选源异常（输出：${perf_out}）"
fi
if [[ "$(perf_get fallback_prefix)" == "https://m2" && "$(perf_get fallback_cdn)" == "true" \
    && "$(perf_get fallback_content)" == "data" ]]; then
    ok '已验证源失效时换备用源并更新结论'
else
    bad "下载备用源切换异常（输出：${perf_out}）"
fi
rm -rf -- "$tmp14"

# ---------- 15/17 修复回归（2.6.18：自更新锁定提交不占 GitHub API 限额） ----------
title '15/17 修复回归（2.6.18）'
tmp15="$(mktemp -d)"
harness15="${tmp15}/harness.sh"
{
    printf '%s\n' "command_exists() { command -v \"\$1\" >/dev/null 2>&1; }"
    fn_body "${ROOT_DIR}/mihomo.sh" fetch_pinned_commit
} >"$harness15"
pin_sha='0123456789abcdef0123456789abcdef01234567'

# info/refs 正常时直接锁定，且不请求 api.github.com（未认证限额 60 次/小时/IP，
# 共享出口被用满即 403，是旧实现频繁告警的根源）
pin_out="$(PIN_SHA="$pin_sha" PIN_URLS="${tmp15}/urls" bash -c '
    source "$1"
    http_get() {
        printf "%s\n" "$1" >>"$PIN_URLS"
        case "$1" in
            *"/info/refs?service=git-upload-pack")
                printf "001e# service=git-upload-pack\n000000a8%s HEAD\000multi_ack thin-pack\n003f%s refs/heads/main\n0000" "$PIN_SHA" "$PIN_SHA"
                ;;
            *) return 1 ;;
        esac
    }
    fetch_pinned_commit "Abcd789JK/mihomo_scripts"
' _ "$harness15" 2>/dev/null)" || pin_out=""
if [[ "$pin_out" == "$pin_sha" ]] && ! grep -q 'api.github.com' "${tmp15}/urls"; then
    ok 'fetch_pinned_commit 经 info/refs 锁定提交（不占 API 限额）'
else
    bad "fetch_pinned_commit info/refs 路径异常（输出：${pin_out}）"
fi

# info/refs 不可达时仍可用 api.github.com 兜底（需要 jq，缺失则跳过此项）
if command -v jq >/dev/null 2>&1; then
    pin_out="$(PIN_SHA="$pin_sha" bash -c '
        source "$1"
        http_get() {
            case "$1" in
                *"api.github.com"*) printf "{\"sha\":\"%s\"}\n" "$PIN_SHA" ;;
                *) return 1 ;;
            esac
        }
        fetch_pinned_commit "Abcd789JK/mihomo_scripts"
    ' _ "$harness15" 2>/dev/null)" || pin_out=""
    if [[ "$pin_out" == "$pin_sha" ]]; then
        ok 'fetch_pinned_commit 在 info/refs 不可达时走 API 兜底'
    else
        bad "fetch_pinned_commit API 兜底异常（输出：${pin_out}）"
    fi
else
    warn '本机缺少 jq，跳过 fetch_pinned_commit API 兜底检查'
fi

# 两条路都失败、或仓库标识非法时返回非 0 且不输出，调用方才会降级到分支地址
pin_bad=0
bash -c 'source "$1"; http_get() { return 1; }; fetch_pinned_commit "Abcd789JK/mihomo_scripts"' \
    _ "$harness15" >/dev/null 2>&1 && pin_bad=1
bash -c 'source "$1"; http_get() { printf "garbage\n"; }; fetch_pinned_commit "Abcd789JK/mihomo_scripts"' \
    _ "$harness15" >/dev/null 2>&1 && pin_bad=1
bash -c 'source "$1"; http_get() { return 99; }; fetch_pinned_commit "../etc"' \
    _ "$harness15" >/dev/null 2>&1 && pin_bad=1
if (( pin_bad == 0 )); then
    ok 'fetch_pinned_commit 失败时返回非 0（不误锁）'
else
    bad 'fetch_pinned_commit 失败路径异常'
fi
rm -rf -- "$tmp15"

# ---------- 16/17 修复回归（2.6.21：选源失效 / 锁定锚定 / 发版前置检查 / 死代码） ----------
title '16/17 修复回归（2.6.21）'
tmp16="$(mktemp -d)"
harness16="${tmp16}/harness.sh"
{
    printf '%s\n' 'log_info() { :; }' 'log_warn() { :; }' 'log_error() { :; }' 'log_success() { :; }'
    printf '%s\n' 'MIRRORS=("https://m1" "https://m2")' 'PROBE_TARGETS=("https://t1")'
    printf '%s\n' 'MIHOMO_VERSION_URL="https://example.com/version.txt"'
    printf '%s\n' 'use_cdn=false' 'url_prefix=""' 'resolved_url=""' 'race_winner=-1' 'source_decided=0' 'source_decided_at=-600' 'tmp_files=()'
    printf '%s\n' 'command_exists() { command -v "$1" >/dev/null 2>&1; }'
    fn_body "${ROOT_DIR}/mihomo.sh" stop_job_tree
    fn_body "${ROOT_DIR}/mihomo.sh" race_probe
    fn_body "${ROOT_DIR}/mihomo.sh" check_network
    fn_body "${ROOT_DIR}/mihomo.sh" resolve_url
    fn_body "${ROOT_DIR}/mihomo.sh" valid_version
    fn_body "${ROOT_DIR}/mihomo.sh" fetch_alpha_version
    fn_body "${ROOT_DIR}/mihomo.sh" fetch_pinned_commit
    fn_body "${ROOT_DIR}/mihomo.sh" wait_active
} >"$harness16"

# check_network 重新探测后，旧选源结论必须失效，否则 resolve_url 仍走旧镜像
out16="$(bash -c '
    source "$1"
    probe_url() { return 0; }
    source_decided=1; source_decided_at=$SECONDS; url_prefix="https://m1"; use_cdn=true
    check_network
    printf "decided=%s prefix=%s cdn=%s\n" "$source_decided" "${url_prefix:-none}" "$use_cdn"
' _ "$harness16" 2>/dev/null)" || out16=""
if [[ "$out16" == "decided=0 prefix=none cdn=false" ]]; then
    ok 'check_network 清除旧选源结论'
else
    bad "check_network 未清旧选源（输出：${out16}）"
fi

# 复用的镜像失效时，fetch_alpha_version 应清结论换源重试，而不是直接报失败
out16="$(bash -c '
    source "$1"
    probe_url() { case "$1" in https://m1/*|https://m2/*) return 1 ;; *) return 0 ;; esac; }
    http_get() { case "$1" in https://m1/*) return 1 ;; *) printf "alpha-abc123" ;; esac; }
    source_decided=1; source_decided_at=$SECONDS; url_prefix="https://m1"; use_cdn=true
    fetch_alpha_version
' _ "$harness16" 2>/dev/null)" || out16=""
if [[ "$out16" == "alpha-abc123" ]]; then
    ok 'fetch_alpha_version 复用源失效时换源重试'
else
    bad "fetch_alpha_version 未换源重试（输出：${out16}）"
fi

# 只有 maintenance 分支时不得误锁；多 main-* 分支 + pipefail 时不得丢已抓到的 SHA
pin16='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
out16="$(PIN_SHA="$pin16" bash -c '
    set -o pipefail
    source "$1"
    http_get() {
        case "$1" in
            *"/info/refs"*) printf "003f%s refs/heads/maintenance\n" "$PIN_SHA" ;;
            *) return 1 ;;
        esac
    }
    fetch_pinned_commit "Abcd789JK/mihomo_scripts"
' _ "$harness16" 2>/dev/null)" || out16=""
if [[ -z "$out16" ]]; then
    ok 'fetch_pinned_commit 不误锁 maintenance 分支'
else
    bad "fetch_pinned_commit 误锁 maintenance（输出：${out16}）"
fi
out16="$(PIN_SHA="$pin16" bash -c '
    set -o pipefail
    source "$1"
    http_get() {
        case "$1" in
            *"/info/refs"*)
                printf "003f%s refs/heads/main\n" "$PIN_SHA"
                i=0; while (( i < 5000 )); do printf "0045%s refs/heads/main-%s\n" "$PIN_SHA" "$i"; i=$((i + 1)); done
                ;;
            *) return 1 ;;
        esac
    }
    fetch_pinned_commit "Abcd789JK/mihomo_scripts"
' _ "$harness16" 2>/dev/null)" || out16=""
if [[ "$out16" == "$pin16" ]]; then
    ok 'fetch_pinned_commit 多分支 pipefail 下不丢 SHA'
else
    bad "fetch_pinned_commit 多分支异常（输出：${out16}）"
fi

# wait_active 在不支持小数 sleep 的环境应退回 sleep 1，而不是空转误判
out16="$(bash -c '
    source "$1"
    service_is_active() { return 1; }
    sleep() { case "$1" in 0.2) return 1 ;; *) printf "fallback\n"; return 0 ;; esac; }
    wait_active 1 || true
' _ "$harness16" 2>/dev/null)" || out16=""
if grep -q fallback <<<"$out16"; then
    ok 'wait_active 小数 sleep 不支持时有兜底'
else
    bad 'wait_active 无 sleep 兜底'
fi

# unzip 警告退出时清单必须保留，符号链接预检不能被绕过
if grep -Fq 'details=$(unzip -Z -l "$zip" 2>/dev/null) || true' "${ROOT_DIR}/install.sh"; then
    ok 'unzip 警告退出时保留条目清单'
else
    bad 'unzip 警告退出仍丢弃条目清单'
fi

# mihomo.sh 不应保留从不调用的 install_webui 死代码与仅它用的 WEBUI_URL
if ! grep -q '^install_webui()' "${ROOT_DIR}/mihomo.sh" \
    && ! grep -q 'WEBUI_URL' "${ROOT_DIR}/mihomo.sh" \
    && grep -q '^install_webui()' "${ROOT_DIR}/install.sh"; then
    ok 'mihomo.sh 无 install_webui 死代码'
else
    bad 'mihomo.sh 仍有 install_webui 死代码'
fi

# release 必须先过 verify（smoke + shellcheck），不能带着红 CI 发版。
# 按 job 结构断言（needs 关系、verify 内含两项检查、无 continue-on-error 放行），
# 只 grep 字符串会假通过。
if awk '
    /^jobs:/ { injobs = 1; next }
    injobs && /^  [a-z-]+:/ { job = $1; sub(/:/, "", job) }
    injobs && job == "verify" && /bash tests\/smoke\.sh/ { smoke = 1 }
    injobs && job == "verify" && /shellcheck -S warning/ { sc = 1 }
    injobs && job == "release" && /^    needs: verify$/ { needs = 1 }
    /continue-on-error/ { coe = 1 }
    END { exit !(smoke && sc && needs && !coe) }
' "${ROOT_DIR}/.github/workflows/release.yml"; then
    ok 'release 发版前先过 smoke + shellcheck'
else
    bad 'release 未设置发版前置检查'
fi
# curl 下载与探测限制重定向只能走 https
if grep -q "proto-redir '=https'" "${ROOT_DIR}/install.sh" \
    && grep -q "proto-redir '=https'" "${ROOT_DIR}/mihomo.sh"; then
    ok 'curl 重定向限制为 https'
else
    bad 'curl 未限制 https 重定向'
fi
rm -rf -- "$tmp16"


# ---------- 17/17 修复回归（2.6.22：下载分档 / 内容换源 / 进程清理 / 锁定镜像） ----------
title '17/17 修复回归（2.6.22）'
tmp17="$(mktemp -d)"
harness17="${tmp17}/harness.sh"
{
    printf '%s\n' 'log_info() { :; }' 'log_warn() { :; }' 'log_error() { :; }' 'log_success() { :; }' 'log_debug() { :; }'
    printf '%s\n' 'MIRRORS=("https://m1" "https://m2")' 'PROBE_TARGETS=("https://t1")'
    printf '%s\n' 'MIHOMO_VERSION_URL="https://example.com/version.txt"' 'MIHOMO_RELEASE="https://example.com/releases"'
    printf '%s\n' 'use_cdn=false' 'url_prefix=""' 'resolved_url=""' 'race_winner=-1' 'source_decided=0' 'source_decided_at=-600' 'tmp_files=()' 'lock_held_dir=""' 'active_job_pids=()' 'channel=alpha'
    printf '%s\n' 'command_exists() { command -v "$1" >/dev/null 2>&1; }'
    for fn17 in cleanup stop_job_tree race_probe check_network resolve_url measure_speed \
        pick_fastest_source http_download fetch_to valid_download download_file valid_version \
        fetch_alpha_version verify_checksum probe_asset asset_exists fetch_pinned_commit wait_active; do
        fn_body "${ROOT_DIR}/mihomo.sh" "$fn17"
    done
} >"$harness17"

# 竞速全失败：返回非 0 且不留胜出下标
if bash -c 'source "$1"; probe_url() { return 1; }; race_probe probe_url https://a https://b' _ "$harness17" 2>/dev/null; then
    bad 'race_probe 全失败仍报成功'
else
    ok 'race_probe 全失败返回非 0'
fi

# 选源过期（>600 秒）必须重探，不能继续复用旧镜像
out17="$(bash -c '
    source "$1"
    probe_url() { case "$1" in https://m2/*) return 0 ;; *) return 1 ;; esac; }
    source_decided=1; source_decided_at=$((SECONDS - 601)); url_prefix="https://m1"; use_cdn=true
    resolve_url "https://example.com/x" probe_url && printf "%s" "$resolved_url"
' _ "$harness17" 2>/dev/null)" || out17=""
if [[ "$out17" == "https://m2/https://example.com/x" ]]; then ok '选源过期后重新探测'; else bad "选源过期未重探（${out17}）"; fi

# 内容层坏源：复用镜像探测成功但返回错误页，重试必须排除该源
out17="$(bash -c '
    source "$1"
    probe_url() { return 0; }
    http_get() { case "$1" in https://m1/*) printf "<html>error</html>" ;; *) printf "alpha-xyz789" ;; esac; }
    source_decided=1; source_decided_at=$SECONDS; url_prefix="https://m1"; use_cdn=true
    fetch_alpha_version
' _ "$harness17" 2>/dev/null)" || out17=""
if [[ "$out17" == "alpha-xyz789" ]]; then ok 'fetch_alpha_version 内容坏源重试排除坏源'; else bad "fetch_alpha_version 未排除坏源（${out17}）"; fi

# verify_checksum 同理：坏源给 HTML 时换源取真校验值，不跳过校验
printf 'kernel-bytes' >"${tmp17}/asset.gz"
sum17="$(sha256sum "${tmp17}/asset.gz" | awk '{print $1}')"
if SUM17="$sum17" bash -c '
    source "$1"
    probe_url() { case "$1" in https://m1/*|https://m2/*) return 0 ;; *) return 1 ;; esac; }
    http_get() { case "$1" in https://m1/*) printf "<html>error</html>" ;; https://m2/*) printf "%s  asset.gz\n" "$SUM17" ;; *) return 1 ;; esac; }
    source_decided=1; source_decided_at=$SECONDS; url_prefix="https://m1"; use_cdn=true
    verify_checksum "$2" asset.gz
' _ "$harness17" "${tmp17}/asset.gz" >/dev/null 2>&1; then
    ok 'verify_checksum 内容坏源重试排除坏源'
else
    bad 'verify_checksum 内容坏源未换源校验'
fi

# download_file：HTML 错误页与空文件都不算成功，换下一源且结论记为好源
out17="$(bash -c '
    source "$1"
    probe_url() { return 0; }
    fetch_to() { case "$1" in https://m1/*) printf "<!DOCTYPE html><html>err</html>" >"$2" ;; https://m2/*) : >"$2" ;; *) printf "real-data" >"$2" ;; esac; }
    source_decided=1; source_decided_at=$SECONDS; url_prefix="https://m1"; use_cdn=true
    download_file "https://example.com/x" "$2/dl" test && printf "%s|%s|%s" "$(cat "$2/dl")" "${url_prefix:-none}" "$use_cdn"
' _ "$harness17" "$tmp17" 2>/dev/null)" || out17=""
if [[ "$out17" == "real-data|none|false" ]]; then ok 'download_file 拒绝 HTML/空文件并换源'; else bad "download_file 内容校验异常（${out17}）"; fi

# 已知直连不通（use_cdn）时备用顺序：镜像在前、直连最后，不白等
out17="$(TMP17="$tmp17" bash -c '
    source "$1"
    resolve_url() { resolved_url="https://m1/$1"; }
    fetch_to() { printf "%s\n" "$1" >>"$TMP17/order"; return 1; }
    use_cdn=true
    download_file "https://example.com/x" "$2/dl2" test 2>/dev/null || true
    paste -sd, "$2/order"
' _ "$harness17" "$tmp17" 2>/dev/null)" || out17=""
if [[ "$out17" == "https://m1/https://example.com/x,https://m2/https://example.com/x,https://example.com/x" ]]; then
    ok '已知直连不通时直连排最后'
else
    bad "下载备用顺序异常（${out17}）"
fi

# .part 路径不可预测（mktemp 后缀），且超大小上限拒绝落盘
out17="$(TMP17="$tmp17" bash -c '
    source "$1"
    resolve_url() { resolved_url="$1"; }
    fetch_to() { printf "%s" "$(basename "$2")" >"$TMP17/partname"; printf "0123456789abcdef" >"$2"; }
    download_file "https://example.com/x" "$2/dl3" test probe_url 8 2>/dev/null || true
    printf "%s|%s" "$(cat "$2/partname")" "$([[ -e "$2/dl3" ]] && echo exists || echo absent)"
' _ "$harness17" "$tmp17" "$tmp17" 2>/dev/null)" || out17=""
if [[ "$out17" =~ ^dl3\.part\..+\|absent$ && "$out17" != "dl3.part|absent" ]]; then
    ok '下载临时文件不可预测且超上限拒绝'
else
    bad "下载临时文件/大小上限异常（${out17}）"
fi

# measure_speed：小错误页字节不足不算速度（curl 与 wget 两分支）
out17="$(bash -c '
    source "$1"
    command_exists() { [[ "$1" == curl ]]; }
    curl() { printf "100 0.10 0.01"; }
    measure_speed "https://example.com/big"
' _ "$harness17" 2>/dev/null)" || out17=""
out17b="$(bash -c '
    source "$1"
    command_exists() { return 1; }
    http_range_size() { printf "1000"; }
    measure_speed "https://example.com/big"
' _ "$harness17" 2>/dev/null)" || out17b=""
if [[ "$out17" == "0" && "$out17b" == "0" ]]; then ok 'measure_speed 小错误页不算虚高速度'; else bad "measure_speed 小样本异常（${out17}/${out17b}）"; fi

# pick_fastest_source 同条件顺序测：直连、镜像1、镜像2 依次测
out17="$(TMP17="$tmp17" bash -c '
    source "$1"
    measure_speed() { printf "%s\n" "$1" >>"$TMP17/order2"; case "$1" in https://m1/*) printf 900 ;; https://m2/*) printf 800 ;; *) printf 100 ;; esac; }
    pick_fastest_source "https://example.com/big" && printf "%s|%s" "$url_prefix" "$(paste -sd, "$2/order2")"
' _ "$harness17" "$tmp17" 2>/dev/null)" || out17=""
if [[ "$out17" == "https://m1|https://example.com/big,https://m1/https://example.com/big,https://m2/https://example.com/big" ]]; then
    ok 'pick_fastest_source 同条件顺序测速'
else
    bad "pick_fastest_source 测速方式异常（${out17}）"
fi

# 内核资产探测覆盖镜像2
if bash -c 'source "$1"; probe_asset() { [[ "$1" == https://m2/* ]]; }; asset_exists "https://example.com/a.gz"' _ "$harness17" 2>/dev/null; then
    ok 'asset_exists 探测全部候选源含镜像2'
else
    bad 'asset_exists 未探镜像2'
fi

# fetch_pinned_commit 直连不通时走镜像锁定，且镜像优先时不先白等直连
pin17='bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
out17="$(PIN_SHA="$pin17" TMP17="$tmp17" bash -c '
    source "$1"
    http_get() {
        printf "%s\n" "$1" >>"$TMP17/pinurls"
        case "$1" in
            https://m1/*"/info/refs"*) printf "003f%s refs/heads/main\n" "$PIN_SHA" ;;
            *) return 1 ;;
        esac
    }
    use_cdn=true
    fetch_pinned_commit "Abcd789JK/mihomo_scripts"
' _ "$harness17" "$tmp17" 2>/dev/null)" || out17=""
if [[ "$out17" == "$pin17" ]] && head -n 1 "${tmp17}/pinurls" | grep -q '^https://m1/'; then
    ok 'fetch_pinned_commit 受限网络走镜像锁定'
else
    bad "fetch_pinned_commit 镜像锁定异常（${out17}）"
fi

# http_download 分档：小文件短超时+大小上限+低速中止，大文件长超时；且不继承 fd9
out17="$(TMP17="$tmp17" bash -c '
    source "$1"
    command_exists() { [[ "$1" == curl ]]; }
    curl() { printf "%s\n" "$*" >>"$TMP17/curlargs"; [[ -e /proc/$$/fd/9 ]] && printf "fd9-open\n" >>"$TMP17/curlargs" || printf "fd9-closed\n" >>"$TMP17/curlargs"; }
    http_download "https://example.com/small" "$2/o1" 120 5242880
    http_download "https://example.com/big" "$2/o2" 900 209715200
    cat "$2/curlargs"
' _ "$harness17" "$tmp17" 9>"${tmp17}/lockfd" 2>/dev/null)" || out17=""
if grep -q -- '--max-time 120' <<<"$out17" && grep -q -- '--max-filesize 5242880' <<<"$out17" \
    && grep -q -- '--speed-limit' <<<"$out17" && grep -q -- '--max-time 900' <<<"$out17" \
    && ! grep -q 'fd9-open' <<<"$out17"; then
    ok 'http_download 超时分档/大小上限/低速中止/不继承 fd9'
else
    bad "http_download 分档异常（${out17}）"
fi

# stop_job_tree：忽略 TERM 的进程限时 KILL 兜底，不无界等待
bash -c 'trap "" TERM; while true; do sleep 1; done' &
stubborn17=$!
sleep 0.2
bash -c 'source "$1"; stop_job_tree "$2"' _ "$harness17" "$stubborn17" 2>/dev/null || true
wait "$stubborn17" 2>/dev/null || true
if kill -0 "$stubborn17" 2>/dev/null; then
    bad 'stop_job_tree 未 KILL 兜底顽固进程'
    kill -9 "$stubborn17" 2>/dev/null || true
else
    ok 'stop_job_tree TERM 后限时 KILL 兜底'
fi

# 竞速进程被 TERM 时子进程不留孤儿（EXIT cleanup 清理登记的竞速子进程）
cat >"${tmp17}/race_parent.sh" <<'EOS'
source "$1"
trap cleanup EXIT
trap 'exit 143' TERM
probe_url() { printf '%s\n' "$$" >"$2/childpid"; exec sleep 30; }
race_probe probe_url https://slow
EOS
bash "${tmp17}/race_parent.sh" "$harness17" "$tmp17" 2>/dev/null &
race_parent17=$!
sleep 0.5
kill -TERM "$race_parent17" 2>/dev/null || true
wait "$race_parent17" 2>/dev/null || true
sleep 0.3
child17="$(cat "${tmp17}/childpid" 2>/dev/null || true)"
if [[ -n "$child17" ]] && kill -0 "$child17" 2>/dev/null; then
    bad '竞速被 TERM 后子进程成孤儿'
    kill -9 "$child17" 2>/dev/null || true
else
    ok '竞速被 TERM 后子进程被清理'
fi

# wait_active 抖动：active 不连续时不误判，连续够次才成功
out17="$(bash -c '
    source "$1"
    n=0
    service_is_active() { n=$((n + 1)); case "$n" in 1|3) return 1 ;; *) return 0 ;; esac; }
    sleep() { :; }
    wait_active 10 && printf "ok-%s" "$n"
' _ "$harness17" 2>/dev/null)" || out17=""
if [[ "$out17" == "ok-13" ]]; then ok 'wait_active 抖动时连续计数'; else bad "wait_active 抖动异常（${out17}）"; fi

# install 独有关键函数：覆盖安装通道默认值 / 参数校验 / 包名映射 / 下载器守卫
harness17i="${tmp17}/harness-install.sh"
{
    printf '%s\n' 'log_info() { :; }' 'log_warn() { :; }' 'log_error() { :; }' 'hr() { :; }'
    printf '%s\n' 'die() { printf "DIE:%s\n" "$*" >&2; exit 1; }' 'usage() { :; }'
    printf '%s\n' 'COLOR_CYAN=""' 'COLOR_GREEN=""' 'COLOR_RESET=""' 'SCRIPT_VERSION="2.6.22"'
    printf '%s\n' 'channel=""' 'pkg_mgr=apt'
    printf 'VERSION_FILE=%q\n' "${tmp17}/version.txt"
    printf '%s\n' 'is_interactive() { return 1; }'
    printf '%s\n' 'command_exists() { command -v "$1" >/dev/null 2>&1; }'
    for fn17 in channel_name choose_channel parse_args pkg_name_for require_downloader; do
        fn_body "${ROOT_DIR}/install.sh" "$fn17"
    done
} >"$harness17i"
printf 'alpha-abc123\n' >"${tmp17}/version.txt"
out17="$(bash -c 'source "$1"; choose_channel; printf "%s" "$channel"' _ "$harness17i" 2>/dev/null)" || out17=""
printf '1.19.35\n' >"${tmp17}/version.txt"
out17b="$(bash -c 'source "$1"; choose_channel; printf "%s" "$channel"' _ "$harness17i" 2>/dev/null)" || out17b=""
if [[ "$out17" == "alpha" && "$out17b" == "stable" ]]; then
    ok 'choose_channel 非交互覆盖安装沿用当前通道'
else
    bad "choose_channel 通道默认值异常（${out17}/${out17b}）"
fi
if bash -c 'source "$1"; parse_args --channel beta' _ "$harness17i" >/dev/null 2>&1; then
    bad 'parse_args 未拒绝无效通道'
elif bash -c 'source "$1"; parse_args --channel alpha; [[ "$channel" == alpha ]]' _ "$harness17i" >/dev/null 2>&1; then
    ok 'parse_args 通道参数校验'
else
    bad 'parse_args 合法通道异常'
fi
out17="$(bash -c 'source "$1"; pkg_mgr=apk; printf "%s %s" "$(pkg_name_for flock)" "$(pkg_name_for pgrep)"; pkg_mgr=dnf; printf " %s" "$(pkg_name_for pgrep)"' _ "$harness17i" 2>/dev/null)" || out17=""
if [[ "$out17" == "util-linux-misc procps procps-ng" ]]; then ok 'pkg_name_for 包名映射'; else bad "pkg_name_for 异常（${out17}）"; fi
if bash -c 'source "$1"; command_exists() { return 1; }; require_downloader' _ "$harness17i" >/dev/null 2>&1; then
    bad 'require_downloader 无下载器未中止'
else
    ok 'require_downloader 无下载器中止'
fi
# 保留安装无订阅沿用旧密钥、面板解压大小上限、卸载 .old 明确提示
if grep -q '保留安装时旧密钥一律沿用' "${ROOT_DIR}/install.sh" \
    && grep -q '解压总大小上限防 zip 炸弹' "${ROOT_DIR}/install.sh" \
    && grep -q '将一并删除暂存的旧目录' "${ROOT_DIR}/mihomo.sh"; then
    ok '旧密钥沿用/解压上限/卸载 .old 提示'
else
    bad '旧密钥沿用/解压上限/卸载提示缺失'
fi

# CI/release：timeout、shellcheck 钉版、Latest 守卫、backfill 验 Tag 内版本、版本正则
wf_bad=0
for wf in ci.yml release.yml; do
    grep -q 'timeout-minutes:' "${ROOT_DIR}/.github/workflows/${wf}" || wf_bad=1
    grep -q 'shellcheck-v0.11.0' "${ROOT_DIR}/.github/workflows/${wf}" || wf_bad=1
done
grep -q 'push|retry)' "${ROOT_DIR}/.github/workflows/release.yml" || wf_bad=1
grep -q '内 mihomo.sh 版本为' "${ROOT_DIR}/.github/workflows/release.yml" || wf_bad=1
grep -qF "(0|[1-9][0-9]*)" "${ROOT_DIR}/.github/workflows/release.yml" || wf_bad=1
if (( wf_bad == 0 )); then ok 'CI/release timeout 与 shellcheck 钉版等守卫'; else bad 'CI/release 守卫缺失'; fi

# 目录锁残留存活检查：持有者 pid 已死时清掉残留并抢锁成功
mkdir -p "${tmp17}/lockhome/lock.d"
printf '999999\n' >"${tmp17}/lockhome/lock.d/pid"
{
    printf '%s\n' 'die() { printf "DIE:%s\n" "$*" >&2; exit 1; }' 'lock_held_dir=""'
    printf '%s\n' 'command_exists() { return 1; }'
    fn_body "${ROOT_DIR}/mihomo.sh" acquire_lock | sed "s|/run/mihomo-scripts|${tmp17}/lockhome|g"
} >"${tmp17}/lock-harness.sh"
if env -u MH_LOCK_HELD -u MH_LOCK_DIR_HELD bash -c 'source "$1"; acquire_lock; [[ -d "$2/lock.d" ]]' _ "${tmp17}/lock-harness.sh" "${tmp17}/lockhome" >/dev/null 2>&1; then
    ok '目录锁残留（pid 已死）自动清理'
else
    bad '目录锁残留未清理'
fi
rm -rf -- "$tmp17"


# ---------- 汇总 ----------
printf '\n'
if (( FAILED == 0 )); then
    printf '\033[32m%s\033[0m\n' "[ PASS ] 全部检查通过（版本 ${EXPECT_VERSION:-unknown}）"
    exit 0
fi
printf '\033[31m%s\033[0m\n' "[FAILED] ${FAILED} 项检查未通过"
exit 1
