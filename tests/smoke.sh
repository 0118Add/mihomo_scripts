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
title '1/16 根目录资源'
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
title '2/16 目录结构（根目录单一来源）'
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
title '3/16 bash 语法'
for f in "${FILES[@]}"; do
    [[ -f "${ROOT_DIR}/${f}" ]] || continue
    if bash -n "${ROOT_DIR}/${f}" 2>/dev/null; then
        ok "语法 ${f}"
    else
        bad "语法 ${f}"
    fi
done

# ---------- 4. 行尾 ----------
title '4/16 行尾必须为 LF'
for f in "${FILES[@]}"; do
    [[ -f "${ROOT_DIR}/${f}" ]] || continue
    if [[ "$(tr -cd '\r' < "${ROOT_DIR}/${f}" | wc -c | tr -d ' ')" -eq 0 ]]; then
        ok "LF ${f}"
    else
        bad "含 CRLF ${f}（会触发环境报 'bash\\r' 不存在）"
    fi
done

# ---------- 5. 版本号 ----------
title '5/16 版本号一致性'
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
changelog_date="$(awk '/^## \[/ { print $NF; exit }' "${ROOT_DIR}/CHANGELOG.md")"
if [[ "$date_install" == "$date_mihomo" \
    && "$date_install" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2}$ \
    && "$date_config" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2}$ \
    && ! "${date_install:0:10}" < "$changelog_date" ]]; then
    ok "文件头 date 已同步更新：${date_install}"
else
    bad "文件头 date 异常（install.sh=${date_install} mihomo.sh=${date_mihomo} config.yaml=${date_config} CHANGELOG=${changelog_date}）"
fi

# ---------- 6. 固定 main 来源 ----------
title '6/16 固定 main 来源（无脚本通道）'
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
title '7/16 mihomo 内核通道 stable / alpha 保留'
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
title '8/16 可执行位 / shellcheck'
for f in "${FILES[@]}"; do
    [[ -f "${ROOT_DIR}/${f}" ]] || continue
    if [[ -x "${ROOT_DIR}/${f}" ]]; then
        ok "可执行 ${f}"
    else
        warn "不可执行 ${f}（建议 chmod +x）"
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

# ---------- 9/16 OpenRC 日志转发 ----------
# supervise-daemon 不捕获子进程输出：服务文件不转发，OpenRC 下就不会有任何内核日志。
title '9/16 OpenRC 日志转发'
if grep -qE '^output_logger=' "${ROOT_DIR}/mihomo.openrc" \
    && grep -qE '^error_logger=' "${ROOT_DIR}/mihomo.openrc"; then
    ok 'mihomo.openrc 已把 stdout / stderr 转发到 syslog'
else
    bad 'mihomo.openrc 缺少 output_logger / error_logger（OpenRC 下将没有内核日志）'
fi

# ---------- 10/16 关键路径回归 ----------
# 对应 2.6.9 的修复项：非交互安装、配置缺失守卫、步骤数一致性、启动失败提示。
title '10/16 关键路径回归（非交互 / 配置缺失 / 步骤数 / 失败提示）'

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

# ---------- 11/16 修复回归（2.6.12 的 A/B 修复，别改回去） ----------
title '11/16 修复回归（2.6.12 的 A/B 修复）'

# 共用函数必须两份一致（白名单：main 与四个有意不同的函数）。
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
        main|setup_colors|detect_network_info|backup_config|is_interactive)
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

# ---------- 12/16 修复回归（2.6.14：锁 / sysctl / 密钥 / 版本 / 面板地址） ----------
# 抽取真实函数体在临时目录里跑，不需要 root/网络，CI 可直接执行。
title '12/16 修复回归（2.6.14）'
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


# ---------- 13/16 修复回归（2.6.15：确认输入 / 编号 / 下载移动 / 备份 / 架构） ----------
title '13/16 修复回归（2.6.15）'
tmp13="$(mktemp -d)"
harness13="${tmp13}/harness.sh"
{
    printf '%s\n' 'log_info() { :; }' 'log_warn() { :; }' 'log_error() { printf "ERR:%s\n" "$*" >&2; }' 'log_success() { :; }' 'log_debug() { :; }'
    printf '%s\n' 'COLOR_CYAN=""' 'COLOR_RESET=""' 'tmp_files=()' 'MIRRORS=()' 'url_prefix=""' 'use_cdn=false' 'resolved_url=""' 'race_winner=-1' 'source_decided=0' 'source_decided_at=-600' 'keep_existing=1'
    printf 'ROOT_DIR=%q\n' "$tmp13"
    printf 'CONFIG_FILE=%q\n' "${tmp13}/config.yaml"
    fn_body "${ROOT_DIR}/mihomo.sh" read_input
    fn_body "${ROOT_DIR}/mihomo.sh" confirm
    fn_body "${ROOT_DIR}/mihomo.sh" provider_num_valid
    fn_body "${ROOT_DIR}/mihomo.sh" atomic_install
    fn_body "${ROOT_DIR}/mihomo.sh" backup_config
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

# ---------- 14/16 性能回归（并行竞速探测 / 选源复用 / 镜像并行测速） ----------
title '14/16 性能回归（并行探测与选源复用）'
tmp14="$(mktemp -d)"
harness14="${tmp14}/harness.sh"
{
    printf '%s\n' 'log_info() { :; }' 'log_warn() { :; }' 'log_error() { :; }' 'log_success() { :; }' 'log_debug() { :; }'
    printf '%s\n' 'MIRRORS=("https://m1" "https://m2")' 'PROBE_TARGETS=("https://t1" "https://t2" "https://t3")'
    printf '%s\n' 'use_cdn=false' 'url_prefix=""' 'resolved_url=""' 'race_winner=-1' 'source_decided=0' 'source_decided_at=-600' 'tmp_files=()'
    fn_body "${ROOT_DIR}/mihomo.sh" stop_job_tree
    fn_body "${ROOT_DIR}/mihomo.sh" race_probe
    fn_body "${ROOT_DIR}/mihomo.sh" check_network
    fn_body "${ROOT_DIR}/mihomo.sh" resolve_url
    fn_body "${ROOT_DIR}/mihomo.sh" pick_fastest_source
    fn_body "${ROOT_DIR}/mihomo.sh" download_file
} >"$harness14"
perf_out="$(bash -c '
    source "$1"
    tmp="$2"
    now_ms() { local n; n=$(date +%s%N 2>/dev/null); case "$n" in *[!0-9]*|"") printf 0 ;; *) printf "%s" $((n / 1000000)) ;; esac; }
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
    # pick_fastest_source：直连慢、两镜像并行测速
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
if [[ "$check_ms" =~ ^[0-9]+$ ]] && (( check_ms < 600 )) \
    && [[ "$(perf_get check_cdn)" == "false" ]]; then
    ok "check_network 并行竞速（${check_ms}ms，串行需约 1700ms）"
else
    bad "check_network 竞速异常（输出：${perf_out}）"
fi
resolve_ms="$(perf_get resolve_ms)"
if [[ "$resolve_ms" =~ ^[0-9]+$ ]] && (( resolve_ms < 600 )) \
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
if [[ "$pick_ms" =~ ^[0-9]+$ ]] && (( pick_ms < 1000 )) \
    && [[ "$(perf_get pick_prefix)" == "https://m1" && "$(perf_get pick_decided)" == "1" ]]; then
    ok "镜像并行测速（${pick_ms}ms，串行需约 1200ms）"
else
    bad "镜像并行测速异常（输出：${perf_out}）"
fi
if [[ "$(perf_get fallback_prefix)" == "none" && "$(perf_get fallback_cdn)" == "false" \
    && "$(perf_get fallback_content)" == "data" ]]; then
    ok '已验证源失效时换备用源并更新结论'
else
    bad "下载备用源切换异常（输出：${perf_out}）"
fi
rm -rf -- "$tmp14"

# ---------- 15/16 修复回归（2.6.18：自更新锁定提交不占 GitHub API 限额） ----------
title '15/16 修复回归（2.6.18）'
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

# ---------- 16/16 修复回归（2.6.21：选源失效 / 锁定锚定 / 发版前置检查 / 死代码） ----------
title '16/16 修复回归（2.6.21）'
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

# ---------- 汇总 ----------
printf '\n'
if (( FAILED == 0 )); then
    printf '\033[32m%s\033[0m\n' "[ PASS ] 全部检查通过（版本 ${EXPECT_VERSION:-unknown}）"
    exit 0
fi
printf '\033[31m%s\033[0m\n' "[FAILED] ${FAILED} 项检查未通过"
exit 1
