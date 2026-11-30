#!/usr/bin/env bash
# apt 依赖安装的统一重试入口（父/子 workflow 宿主侧 job 隔离安装共用）。
#
# 背景：定时流水线无人值守，apt 下载包时的瞬时镜像/网络故障（SSL reset 等）
# 曾让 tests 门禁失败、当天整条链被跳过。这里收口 update+install 的重试策略：
# 退避重试 5 次，重试耗尽显式失败，绝不带病继续。
# 用法: scripts/apt-install.sh 包名...
set -u
[ "$#" -gt 0 ] || { echo "usage: $0 包名..." >&2; exit 2; }
ok=0
for i in 1 2 3 4 5; do
  if sudo apt-get update && sudo apt-get install -y "$@"; then
    ok=1
    break
  fi
  echo "apt 安装失败（第 $i/5 次），退避重试"
  sleep "${APT_RETRY_SLEEP:-15}"
done
[ "$ok" = 1 ] || { echo "apt 重试耗尽（5 次均失败）" >&2; exit 1; }
