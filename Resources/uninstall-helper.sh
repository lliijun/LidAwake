#!/bin/sh
# 卸载合盖常醒的特权助手。
#
# 规则：
# - 只删除本程序自己的固定文件，不递归删除整个目录；
# - 如果还有未完成的恢复记录（说明系统睡眠可能仍被本程序停用），拒绝卸载，
#   以免出现"没人能恢复、Mac 永远不睡"的状态。
set -eu

LABEL="local.lidawake.mac.helper"
INSTALL_DIR="/Library/Application Support/LidAwake"
HELPER="$INSTALL_DIR/lidawake-helper"
PLIST="/Library/LaunchDaemons/$LABEL.plist"
STATE_DIR="/var/db/LidAwake"
SNAPSHOT="$STATE_DIR/sleep-snapshot.json"
STATE_FILE="$STATE_DIR/helper-state.json"

if [ -f "$SNAPSHOT" ]; then
    echo "错误：仍存在未完成的恢复记录，系统睡眠可能仍处于停用状态，因此没有卸载特权助手。" >&2
    echo "请先在应用里点「恢复系统睡眠」并确认成功后再卸载。" >&2
    echo "如果确认系统睡眠已经恢复正常，可以手工删除：$SNAPSHOT" >&2
    exit 1
fi

/bin/launchctl bootout "system/$LABEL" >/dev/null 2>&1 || true
/bin/rm -f "$HELPER" "$PLIST" "$STATE_FILE"
# 目录为空时才移除，避免误删其它内容。
/bin/rmdir "$INSTALL_DIR" 2>/dev/null || true
/bin/rmdir "$STATE_DIR" 2>/dev/null || true

echo "已卸载特权助手。"
