#!/bin/sh
# 安装合盖常醒的特权助手。
#
# 只能由用户主动触发（一次管理员授权）。脚本内容固定：
#   1. 把随应用附带的 lidawake-helper 复制到 /Library/Application Support/LidAwake/
#   2. 注册 launchd 系统守护进程
# 不接受任何外部参数，不执行任何外部输入。
set -eu

LABEL="local.lidawake.mac.helper"
INSTALL_DIR="/Library/Application Support/LidAwake"
HELPER="$INSTALL_DIR/lidawake-helper"
PLIST="/Library/LaunchDaemons/$LABEL.plist"
SOCKET="/var/run/lidawake-helper.sock"
SRC_DIR="$(cd "$(dirname "$0")" && pwd)"

if [ ! -f "$SRC_DIR/lidawake-helper" ]; then
    echo "错误：应用包内缺少 lidawake-helper，请先运行 ./build.sh。" >&2
    exit 1
fi
if [ ! -f "$SRC_DIR/$LABEL.plist" ]; then
    echo "错误：应用包内缺少 $LABEL.plist，请先运行 ./build.sh。" >&2
    exit 1
fi

# 先停掉旧实例（如果存在），保证安装是幂等的。
/bin/launchctl bootout "system/$LABEL" >/dev/null 2>&1 || true

/usr/bin/install -d -m 0755 -o root -g wheel "$INSTALL_DIR"
/usr/bin/install -m 0755 -o root -g wheel "$SRC_DIR/lidawake-helper" "$HELPER"
/usr/bin/install -m 0644 -o root -g wheel "$SRC_DIR/$LABEL.plist" "$PLIST"

/bin/launchctl bootstrap system "$PLIST"

i=0
while [ "$i" -lt 50 ]; do
    if [ -S "$SOCKET" ]; then
        echo "安装完成：特权助手已启动。"
        exit 0
    fi
    /bin/sleep 0.2
    i=$((i + 1))
done

echo "警告：已安装，但 10 秒内没有出现 ${SOCKET}。" >&2
echo "请查看 /var/log/lidawake-helper.log 排查。" >&2
exit 1
