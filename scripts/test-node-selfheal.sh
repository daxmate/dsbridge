#!/usr/bin/env bash
# dsbridge node 升级自愈自测：
#   场景 1：模式快照（DSBRIDGE_NODE_SNAPSHOT）≠ 当前 node 镜像 → 桥应自行 exit 0；
#   场景 2：正常快照 → 不应误杀，仍存活。
# 用隔离端口与 /tmp 数据目录，不碰生产 launchd 服务、不触发真实邮件请求。
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
TEST_PORT="${DSBRIDGE_TEST_PORT:-8897}"
TEST_HTTP_PORT="${DSBRIDGE_TEST_HTTP_PORT:-8896}"
DATA_DIR="$(mktemp -d /tmp/dsbridge-selfheal-data.XXXXXX)"
LOG_FILE="$(mktemp /tmp/dsbridge-selfheal-log.XXXXXX)"
BRIDGE_PID=""
FAILURES=0

cleanup() {
  if [ -n "${BRIDGE_PID}" ] && kill -0 "${BRIDGE_PID}" 2>/dev/null; then
    kill "${BRIDGE_PID}" 2>/dev/null
    wait "${BRIDGE_PID}" 2>/dev/null
  fi
  rm -rf "${DATA_DIR}" 2>/dev/null
  rm -f "${LOG_FILE}" 2>/dev/null
}
trap cleanup EXIT

pass() { echo "  PASS: $1"; }
fail() { echo "  FAIL: $1"; FAILURES=$((FAILURES + 1)); }

# worktree 里 cert.pem/key.pem 被 .gitignore 忽略；缺失则从主检出复制（仅本机测试，不提交）
for f in cert.pem key.pem; do
  if [ ! -f "${REPO_DIR}/${f}" ]; then
    COMMON_DIR="$(git -C "${REPO_DIR}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"
    if [ -n "${COMMON_DIR}" ]; then
      MAIN_DIR="$(dirname "${COMMON_DIR}")"
      if [ -f "${MAIN_DIR}/${f}" ]; then cp "${MAIN_DIR}/${f}" "${REPO_DIR}/${f}"; fi
    fi
  fi
done
if [ ! -f "${REPO_DIR}/cert.pem" ] || [ ! -f "${REPO_DIR}/key.pem" ]; then
  echo "缺少 cert.pem / key.pem，无法启动测试桥" >&2
  exit 2
fi

echo "== 场景 1：node 镜像变化 → 自行 exit 0 =="
DSBRIDGE_PORT="${TEST_PORT}" DSBRIDGE_HTTP_PORT="${TEST_HTTP_PORT}" DSBRIDGE_DATA_DIR="${DATA_DIR}" \
DSBRIDGE_NODE_SNAPSHOT="/nonexistent/node-镜像" DSBRIDGE_NODE_WATCH_MS=300 \
node "${REPO_DIR}/bridge.js" > "${LOG_FILE}" 2>&1 &
BRIDGE_PID=$!

EXITED=0
for i in $(seq 1 50); do
  if ! kill -0 "${BRIDGE_PID}" 2>/dev/null; then EXITED=1; break; fi
  sleep 0.1
done

if [ "${EXITED}" != "1" ]; then
  fail "桥未在 ~5s 内自行退出"
  kill "${BRIDGE_PID}" 2>/dev/null
  wait "${BRIDGE_PID}" 2>/dev/null
else
  wait "${BRIDGE_PID}"
  EXIT_CODE=$?
  BRIDGE_PID=""
  [ "${EXIT_CODE}" -eq 0 ] && pass "退出码 0" || fail "退出码 ${EXIT_CODE}（应为 0）"
  if grep -q "node 镜像变更" "${LOG_FILE}" && grep -q "/nonexistent/node-镜像" "${LOG_FILE}"; then
    pass "日志含 node 镜像变更（旧快照 → 新路径）"
  else
    fail "日志缺少 node 镜像变更字样"
  fi
fi

echo "== 场景 2（对照）：镜像未变 → 不误杀 =="
: > "${LOG_FILE}"
DSBRIDGE_PORT="${TEST_PORT}" DSBRIDGE_HTTP_PORT="${TEST_HTTP_PORT}" DSBRIDGE_DATA_DIR="${DATA_DIR}" \
DSBRIDGE_NODE_WATCH_MS=300 \
node "${REPO_DIR}/bridge.js" > "${LOG_FILE}" 2>&1 &
BRIDGE_PID=$!
sleep 1.5
if kill -0 "${BRIDGE_PID}" 2>/dev/null; then
  pass "1.5s 后仍存活（未误杀）"
else
  fail "桥被误杀 / 提前退出"
fi
if grep -q "node 镜像变更" "${LOG_FILE}"; then
  fail "对照场景日志不应出现镜像变更"
else
  pass "对照场景无镜像变更日志"
fi

echo "=============================="
if [ "${FAILURES}" -eq 0 ]; then
  echo "全部通过"
  exit 0
else
  echo "失败 ${FAILURES} 项"
  exit 1
fi
