#!/usr/bin/env bash
# dsbridge 邮件接口授权触发脚本：POST /mails 一次，按返回给出可操作提示。
# 不重启服务、不改系统设置。
set -u

BASE="${DSBRIDGE_HTTP:-http://127.0.0.1:8786}"
URL="${BASE%/}/mails"
PAYLOAD='{"mailbox":"INBOX","offset":0,"limit":20,"refresh":true}'
BODY_FILE="$(mktemp /tmp/dsbridge-mail-perm.XXXXXX)"
trap 'rm -f "$BODY_FILE"' EXIT

CODE="$(curl -sS --max-time 20 -o "$BODY_FILE" -w '%{http_code}' \
  -X POST "$URL" -H 'Content-Type: application/json' -d "$PAYLOAD")" || {
  echo "请求 ${URL} 失败（本地桥未启动？）"
  exit 2
}

STATUS="$(node -e '
const fs = require("fs");
let j;
try { j = JSON.parse(fs.readFileSync(process.argv[1], "utf8")); } catch { console.log("INVALID"); process.exit(0); }
if (j && j.ok === true) console.log("OK");
else if (j && j.error === "mail-no-permission") console.log("DENIED");
else console.log("ERROR:" + String((j && j.error) || "unknown"));
' "$BODY_FILE" 2>/dev/null)" || STATUS="INVALID"

case "$STATUS" in
  OK)
    echo "邮件接口正常"
    ;;
  DENIED)
    echo "缺少「邮件」自动化权限（osascript -1743）。"
    echo "1) 打开 系统设置 → 隐私与安全性 → 自动化"
    echo "2) 在列表中找到 node（dsbridge 本地桥的运行时），勾选其下的「邮件」"
    echo "3) 回到本机点刷新/重试，弹出授权框时点「允许」"
    exit 3
    ;;
  ERROR:*)
    echo "邮件接口返回错误：${STATUS#ERROR:}"
    exit 1
    ;;
  *)
    echo "邮件接口返回非预期内容（HTTP ${CODE}）："
    cat "$BODY_FILE"
    echo
    exit 1
    ;;
esac
