#!/usr/bin/env bash

# --------------------------------------------------
# name   : tests/smoke.sh
# desc   : 静态自检 —— 结构 / 语法 / 行尾 / 版本 / 固定 main 来源 / 内核通道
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
title '1/9 根目录资源'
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
title '2/9 目录结构（根目录单一来源）'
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
title '3/9 bash 语法'
for f in "${FILES[@]}"; do
    [[ -f "${ROOT_DIR}/${f}" ]] || continue
    if bash -n "${ROOT_DIR}/${f}" 2>/dev/null; then
        ok "语法 ${f}"
    else
        bad "语法 ${f}"
    fi
done

# ---------- 4. 行尾 ----------
title '4/9 行尾必须为 LF'
for f in "${FILES[@]}"; do
    [[ -f "${ROOT_DIR}/${f}" ]] || continue
    if [[ "$(tr -cd '\r' < "${ROOT_DIR}/${f}" | wc -c | tr -d ' ')" -eq 0 ]]; then
        ok "LF ${f}"
    else
        bad "含 CRLF ${f}（会触发环境报 'bash\\r' 不存在）"
    fi
done

# ---------- 5. 版本号 ----------
title '5/9 版本号一致性'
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

# ---------- 6. 固定 main 来源 ----------
title '6/9 固定 main 来源（无脚本通道）'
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
title '7/9 mihomo 内核通道 stable / alpha 保留'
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
title '8/9 可执行位 / shellcheck'
for f in "${FILES[@]}"; do
    [[ -f "${ROOT_DIR}/${f}" ]] || continue
    if [[ -x "${ROOT_DIR}/${f}" ]]; then
        ok "可执行 ${f}"
    else
        warn "不可执行 ${f}（建议 chmod +x）"
    fi
done

if command -v shellcheck >/dev/null 2>&1; then
    for f in "${FILES[@]}"; do
        [[ -f "${ROOT_DIR}/${f}" ]] || continue
        if shellcheck -S error -x "${ROOT_DIR}/${f}" >/dev/null 2>&1; then
            ok "shellcheck ${f}"
        else
            bad "shellcheck 报 error ${f}"
        fi
    done
else
    warn '未安装 shellcheck，跳过该检查（CI 中会执行）'
fi

# ---------- 9/9 OpenRC 日志转发与查看 ----------
# supervise-daemon 不捕获子进程输出：服务文件不转发，OpenRC 下就不会有任何内核日志。
title '9/9 OpenRC 日志转发与查看'
if grep -qE '^output_logger=' "${ROOT_DIR}/mihomo.openrc" \
    && grep -qE '^error_logger=' "${ROOT_DIR}/mihomo.openrc"; then
    ok 'mihomo.openrc 已把 stdout / stderr 转发到 syslog'
else
    bad 'mihomo.openrc 缺少 output_logger / error_logger（OpenRC 下将没有内核日志）'
fi
if grep -q 'logread' "${ROOT_DIR}/mihomo.sh"; then
    ok 'mihomo.sh 提供 OpenRC 日志查看入口'
else
    bad 'mihomo.sh 缺少 OpenRC 日志查看入口（logread）'
fi

# ---------- 汇总 ----------
printf '\n'
if (( FAILED == 0 )); then
    printf '\033[32m%s\033[0m\n' "[ PASS ] 全部检查通过（版本 ${EXPECT_VERSION:-unknown}）"
    exit 0
fi
printf '\033[31m%s\033[0m\n' "[FAILED] ${FAILED} 项检查未通过"
exit 1
