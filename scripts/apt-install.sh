#!/usr/bin/env bash
# apt 依赖安装的统一重试入口（父/子 workflow 宿主侧 job 隔离安装共用）。
#
# 背景：定时流水线无人值守，宿主侧 apt 故障曾让 tests 门禁失败、当天整条链被
# 跳过。已观察到的两类故障与对策：
#   * 瞬时下载故障（SSL reset 等）：退避重试即可自愈；
#   * runner 镜像偶发丢失 Ubuntu 官方 apt 源（2026-12-10：update 只剩第三方
#     源，索引无 universe，install 报 Unable to locate package）：重试无效，
#     重建源文件并刷新索引后可自愈。
# 重试 5 次，重试耗尽显式失败，绝不带病继续。
# 路径可用环境变量覆盖（默认真实系统路径；测试注入临时路径）。
# 用法: scripts/apt-install.sh 包名...
set -u
[ "$#" -gt 0 ] || { echo "usage: $0 包名..." >&2; exit 2; }

APT_OS_RELEASE="${APT_OS_RELEASE:-/etc/os-release}"
APT_MIRRORS_FILE="${APT_MIRRORS_FILE:-/etc/apt/apt-mirrors.txt}"
APT_SOURCES_FILE="${APT_SOURCES_FILE:-/etc/apt/sources.list.d/ubuntu.sources}"

# 重建 Ubuntu 官方源：套件名取自 os-release；URI 优先复用 runner 的区域镜像表
# （同一根路径同时承载 security pocket），镜像表缺失时回退标准归档地址。
rebuild_apt_sources() {
  local codename uris body
  codename=$(sed -n 's/^VERSION_CODENAME="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' \
    "$APT_OS_RELEASE" 2>/dev/null)
  if [ -z "$codename" ]; then
    echo "无法从 $APT_OS_RELEASE 确定 Ubuntu 套件名，跳过源重建" >&2
    return 1
  fi
  if [ -s "$APT_MIRRORS_FILE" ]; then
    uris="mirror+file://$APT_MIRRORS_FILE"
  else
    uris="http://archive.ubuntu.com/ubuntu"
  fi
  body="Types: deb
URIs: $uris
Suites: $codename $codename-updates $codename-backports $codename-security
Components: main restricted universe multiverse"
  # 显式声明签名密钥环；文件缺失时 apt 回退默认信任集
  if [ -e /usr/share/keyrings/ubuntu-archive-keyring.gpg ]; then
    body="$body
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg"
  fi
  sudo mkdir -p "$(dirname "$APT_SOURCES_FILE")"
  printf '%s\n' "$body" | sudo tee "$APT_SOURCES_FILE" > /dev/null
  echo "已重建 Ubuntu apt 源：$APT_SOURCES_FILE（套件 $codename）"
}

ok=0
for i in 1 2 3 4 5; do
  install_out=""
  if sudo apt-get update && install_out=$(sudo apt-get install -y "$@" 2>&1); then
    ok=1
    break
  fi
  # install 的输出已被捕获，回显保证错误对日志可见
  [ -n "$install_out" ] && printf '%s\n' "$install_out"
  # Unable to locate = 索引级故障（典型：runner 丢失 Ubuntu 官方源），
  # 单纯重试无效；重建源并刷新索引后再进入下一次重试。
  if printf '%s\n' "$install_out" | grep -q "Unable to locate package"; then
    echo "检测到 apt 索引缺失，尝试重建 Ubuntu 源"
    rebuild_apt_sources || true
  fi
  echo "apt 安装失败（第 $i/5 次），退避重试"
  sleep "${APT_RETRY_SLEEP:-15}"
done
[ "$ok" = 1 ] || { echo "apt 重试耗尽（5 次均失败）" >&2; exit 1; }
