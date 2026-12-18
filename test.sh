#!/bin/bash
# 运行全部自动化测试（纯离线、无副作用：不改电源状态、不写系统目录、不启动服务、不提权）。
# 测试失败会直接返回非零退出码，不会被吞掉。
set -euo pipefail
cd "$(dirname "$0")"

LOG="$(mktemp -t lidawake-tests)"
trap 'rm -f "$LOG"' EXIT

echo "==> 单元测试"
swift test 2>&1 | tee "$LOG"
grep -E "Executed [0-9]+ tests, with" "$LOG" | tail -4

echo
echo "==> 构建校验（警告视为错误）"
swift build -c release -Xswiftc -warnings-as-errors >/dev/null
echo "release 构建通过"

echo
echo "==> 只读自检（--check，不修改任何系统状态）"
".build/release/LidAwake" --check
