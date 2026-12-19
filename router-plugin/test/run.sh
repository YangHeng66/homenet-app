#!/bin/sh
# 在 OpenWrt 容器里跑插件测试（由 scripts/router-test.mjs 调用，仓库挂载在 /src）。
#   单测：test/*_test.uc，直接 require 插件的 ucode 模块
#   集成：test/integration.sh 和 test/subs.sh，装插件、起 ubusd + rpcd，经 ubus 调方法、检查 nft 和 uci
# 参数 unit / integration / subs；三部分互不依赖，各在自己的容器里并行跑
set -e
cd /src/router-plugin
LIB=files/usr/share/ucode
case "$1" in
	integration) exec sh test/integration.sh ;;
	subs) exec sh test/subs.sh ;;
esac
fail=0
for f in test/*_test.uc; do
	ucode -L "$LIB" -L test "$f" || fail=1
done
exit $fail
