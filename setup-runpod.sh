#!/usr/bin/env bash
# ============================================================================
# RunPod 一键初始化脚本 — GitHub SSH + Codex + Claude Code
#
# 功能:
#   1. GitHub SSH: 从 /workspace/.bootstrap/ssh-key 恢复专用私钥到 ~/.ssh
#   2. 前置依赖: Node.js / npm，npm 持久化到 /workspace
#   3. Codex:    安装 + ~/.codex → /workspace/.codex 软链接
#   4. Claude:   安装 + ~/.claude → /workspace/.claude 软链接
#
# 用法:
#   bash /workspace/.bootstrap/setup-runpod.sh          # 安装全部并初始化 GitHub SSH
#   bash /workspace/.bootstrap/setup-runpod.sh codex    # 只装 codex（仍会尝试初始化 GitHub SSH）
#   bash /workspace/.bootstrap/setup-runpod.sh claude   # 只装 claude（仍会尝试初始化 GitHub SSH）
# ============================================================================

set -Eeuo pipefail

# ── 配置 ────────────────────────────────────────────────────────────────────
WORKSPACE="/workspace"
BOOTSTRAP_DIR="${WORKSPACE}/.bootstrap"
SSH_KEY_DIR="${BOOTSTRAP_DIR}/ssh-key"
GITHUB_SSH_KEY_PATH="${PERSISTED_SSH_KEY_PATH:-${SSH_KEY_DIR}/github_runpod_ed25519}"
GITHUB_SSH_PUB_PATH="${GITHUB_SSH_KEY_PATH}.pub"
NPM_GLOBAL_PREFIX="${WORKSPACE}/.npm-global"
NPM_CACHE_DIR="${WORKSPACE}/.npm-cache"
BASHRC="${HOME}/.bashrc"

# Codex
CODEX_PERSIST="${WORKSPACE}/.codex"
CODEX_HOME_DIR="${HOME}/.codex"
CODEX_NPM_PKG="@openai/codex"

# Claude Code
CLAUDE_PERSIST="${WORKSPACE}/.claude"
CLAUDE_HOME_DIR="${HOME}/.claude"
CLAUDE_NPM_PKG="@anthropic-ai/claude-code"

# ── 工具函数 ─────────────────────────────────────────────────────────────────
log()  { printf '\033[1;34m[setup]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[setup]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[setup] ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

append_if_missing() {
  local line="$1" file="$2"
  touch "$file"
  grep -qxF "$line" "$file" 2>/dev/null || printf '%s\n' "$line" >> "$file"
}

# ── 1. GitHub SSH ───────────────────────────────────────────────────────────
setup_github_ssh() {
  log "━━━ Setting up GitHub SSH ━━━"

  if [ ! -f "${GITHUB_SSH_KEY_PATH}" ]; then
    warn "GitHub private key not found: ${GITHUB_SSH_KEY_PATH}"
    warn "Create one with: ssh-keygen -t ed25519 -C \"runpod\" -f ${GITHUB_SSH_KEY_PATH} -N \"\""
    warn "Then add ${GITHUB_SSH_PUB_PATH} to GitHub -> Settings -> SSH and GPG keys"
    echo
    return 0
  fi

  mkdir -p "${HOME}/.ssh"
  chmod 700 "${HOME}/.ssh"

  cp "${GITHUB_SSH_KEY_PATH}" "${HOME}/.ssh/id_ed25519"
  chmod 600 "${HOME}/.ssh/id_ed25519"

  ssh-keyscan github.com > "${HOME}/.ssh/known_hosts"
  chmod 644 "${HOME}/.ssh/known_hosts"

  cat > "${HOME}/.ssh/config" <<'EOF_SSH'
Host github.com
  HostName github.com
  User git
  IdentityFile ~/.ssh/id_ed25519
  IdentitiesOnly yes
EOF_SSH
  chmod 600 "${HOME}/.ssh/config"

  if command -v git >/dev/null 2>&1; then
    git config --global url."git@github.com:".insteadOf "https://github.com/"

    if [[ -n "${GIT_USER_NAME:-}" ]]; then
      git config --global user.name "$GIT_USER_NAME"
    fi

    if [[ -n "${GIT_USER_EMAIL:-}" ]]; then
      git config --global user.email "$GIT_USER_EMAIL"
    fi
  else
    warn "git not found yet; skipped git URL rewrite and user config"
  fi

  log "GitHub SSH key : ${GITHUB_SSH_KEY_PATH}"
  if [ -f "${GITHUB_SSH_PUB_PATH}" ]; then
    log "GitHub pub key : ${GITHUB_SSH_PUB_PATH}"
  fi
  echo
}

# ── 2. Node.js / npm ────────────────────────────────────────────────────────
ensure_node_and_npm() {
  if command -v node >/dev/null 2>&1 && command -v npm >/dev/null 2>&1; then
    log "Found node $(node -v), npm $(npm -v)"
    return 0
  fi

  log "node/npm not found, installing Node.js 20 LTS..."

  if command -v apt-get >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq curl ca-certificates gnupg >/dev/null
    curl -fsSL https://deb.nodesource.com/setup_20.x | bash - >/dev/null 2>&1
    apt-get install -y -qq nodejs >/dev/null
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y -q nodejs npm
  elif command -v yum >/dev/null 2>&1; then
    yum install -y -q nodejs npm
  elif command -v apk >/dev/null 2>&1; then
    apk add --no-cache nodejs npm
  else
    die "No supported package manager. Install Node.js manually."
  fi

  command -v node >/dev/null 2>&1 || die "node install failed"
  command -v npm  >/dev/null 2>&1 || die "npm install failed"
  log "Installed node $(node -v), npm $(npm -v)"
}

# ── 3. npm 持久化 ───────────────────────────────────────────────────────────
setup_npm_persistence() {
  mkdir -p "${NPM_GLOBAL_PREFIX}/bin" "${NPM_CACHE_DIR}"

  export PATH="${NPM_GLOBAL_PREFIX}/bin:${PATH}"
  export npm_config_cache="${NPM_CACHE_DIR}"
  npm config set prefix "${NPM_GLOBAL_PREFIX}" >/dev/null

  append_if_missing "export PATH=${NPM_GLOBAL_PREFIX}/bin:\$PATH" "${BASHRC}"
  append_if_missing "export npm_config_cache=${NPM_CACHE_DIR}" "${BASHRC}"

  log "npm global prefix → ${NPM_GLOBAL_PREFIX}"
  log "npm cache dir     → ${NPM_CACHE_DIR}"
}

# ── 4. 通用软链接迁移 ───────────────────────────────────────────────────────
symlink_persist() {
  local home_dir="$1" persist_dir="$2" label="$3"
  local backup_path=""

  mkdir -p "${persist_dir}"
  chmod 700 "${persist_dir}"

  if [ -L "${home_dir}" ]; then
    local target
    target="$(readlink -f "${home_dir}")"
    if [ "${target}" = "$(readlink -f "${persist_dir}")" ]; then
      log "${label}: symlink already correct (${home_dir} → ${persist_dir})"
    else
      ln -sfn "${persist_dir}" "${home_dir}"
      log "${label}: updated symlink → ${persist_dir}"
    fi
  elif [ -d "${home_dir}" ]; then
    backup_path="${home_dir}.pre-runpod-backup.$(date -u +%Y%m%dT%H%M%SZ)"
    log "${label}: merging existing ${home_dir} → ${persist_dir}"
    cp -a "${home_dir}/." "${persist_dir}/"
    mv "${home_dir}" "${backup_path}"
    ln -sfn "${persist_dir}" "${home_dir}"
    warn "${label}: old dir backed up to ${backup_path}"
  elif [ -e "${home_dir}" ]; then
    backup_path="${home_dir}.pre-runpod-backup.$(date -u +%Y%m%dT%H%M%SZ)"
    mv "${home_dir}" "${backup_path}"
    ln -sfn "${persist_dir}" "${home_dir}"
    warn "${label}: old file backed up to ${backup_path}"
  else
    ln -sfn "${persist_dir}" "${home_dir}"
    log "${label}: created symlink ${home_dir} → ${persist_dir}"
  fi
}

# ── 5. 环境变量写入 ──────────────────────────────────────────────────────────
write_env_file() {
  local persist_dir="$1" env_file="$1/env.sh"
  shift
  : > "${env_file}"
  for pair in "$@"; do
    printf 'export %s\n' "$pair" >> "${env_file}"
  done
  chmod 0644 "${env_file}"

  local source_line="[ -f \"${env_file}\" ] && . \"${env_file}\""
  append_if_missing "${source_line}" "${BASHRC}"
}

# ── 6. 安装 npm 全局包 ──────────────────────────────────────────────────────
install_npm_pkg() {
  local pkg="$1" cmd="$2"

  if command -v "${cmd}" >/dev/null 2>&1; then
    log "${cmd} already installed, upgrading..."
    npm i -g "${pkg}@latest" 2>&1 | tail -1
  else
    log "Installing ${pkg}..."
    npm i -g "${pkg}" 2>&1 | tail -1
  fi

  hash -r
  command -v "${cmd}" >/dev/null 2>&1 || die "${cmd} not found after install"
}

# ── 7. Codex 完整安装 ───────────────────────────────────────────────────────
setup_codex() {
  log "━━━ Setting up Codex ━━━"

  symlink_persist "${CODEX_HOME_DIR}" "${CODEX_PERSIST}" "Codex"

  mkdir -p "${CODEX_PERSIST}/sqlite" "${CODEX_PERSIST}/log"
  write_env_file "${CODEX_PERSIST}" \
    "CODEX_HOME=${CODEX_PERSIST}" \
    "CODEX_SQLITE_HOME=${CODEX_PERSIST}/sqlite"

  # shellcheck disable=SC1091
  . "${CODEX_PERSIST}/env.sh"

  install_npm_pkg "${CODEX_NPM_PKG}" "codex"

  log "Codex version : $(codex --version)"
  log "Codex path    : $(command -v codex)"
  log "CODEX_HOME    : ${CODEX_HOME}"

  if [ -f "${CODEX_PERSIST}/auth.json" ]; then
    log "Codex auth    : found ✓"
  else
    warn "Codex auth    : not found — run 'codex' to sign in"
  fi
  echo
}

# ── 8. Claude Code 完整安装 ──────────────────────────────────────────────────
setup_claude() {
  log "━━━ Setting up Claude Code ━━━"

  symlink_persist "${CLAUDE_HOME_DIR}" "${CLAUDE_PERSIST}" "Claude"

  write_env_file "${CLAUDE_PERSIST}" \
    "CLAUDE_CONFIG_DIR=${CLAUDE_PERSIST}"

  # shellcheck disable=SC1091
  . "${CLAUDE_PERSIST}/env.sh"

  install_npm_pkg "${CLAUDE_NPM_PKG}" "claude"

  log "Claude version : $(claude --version)"
  log "Claude path    : $(command -v claude)"
  log "Config dir     : ${CLAUDE_PERSIST}"

  if [ -f "${CLAUDE_PERSIST}/.credentials.json" ]; then
    log "Claude auth    : found ✓"
  else
    warn "Claude auth    : not found — run 'claude' to sign in"
  fi
  echo
}

# ── 9. 最终状态汇总 ──────────────────────────────────────────────────────────
print_summary() {
  log "━━━ Summary ━━━"
  log "GitHub key path : ${GITHUB_SSH_KEY_PATH}"
  log "npm global      : ${NPM_GLOBAL_PREFIX}"
  log "npm cache       : ${NPM_CACHE_DIR}"
  [ "${do_codex}" = true ]  && log "Codex config    : ${CODEX_HOME_DIR} → ${CODEX_PERSIST}"
  [ "${do_claude}" = true ] && log "Claude config   : ${CLAUDE_HOME_DIR} → ${CLAUDE_PERSIST}"
  log ""
  log "Run 'source ~/.bashrc' or open a new shell to apply env vars."
}

# ── main ─────────────────────────────────────────────────────────────────────
main() {
  do_codex=true
  do_claude=true

  if [ $# -gt 0 ]; then
    do_codex=false
    do_claude=false
    for arg in "$@"; do
      case "${arg}" in
        codex)  do_codex=true  ;;
        claude) do_claude=true ;;
        all)    do_codex=true; do_claude=true ;;
        *)      die "Unknown argument: ${arg}. Use: codex, claude, or all" ;;
      esac
    done
  fi

  log "━━━ RunPod Setup ━━━"
  log "Targets: $(${do_codex} && echo 'codex ')$(${do_claude} && echo 'claude')"
  echo

  setup_github_ssh
  ensure_node_and_npm
  setup_npm_persistence
  echo

  [ "${do_codex}" = true ]  && setup_codex
  [ "${do_claude}" = true ] && setup_claude

  print_summary
}

main "$@"
