#!/bin/sh
# HomeNet 路由器插件 homectl 安装脚本（OpenWrt 23.05 起，推荐 25.12）。
# 用法：把 homectl-<版本>.tar.gz 传到路由器 /tmp，解压后在解压目录里执行 sh install.sh
# 只新增文件、登记一行带 #homectl 标记的 cron；不改 nikki、防火墙、Wi-Fi 的任何配置。
set -e
cd "$(dirname "$0")"
VER=$(cat VERSION)
say() { echo "[homectl] $*"; }
die() { echo "[homectl] 错误：$*" >&2; exit 1; }

[ "$(id -u)" = 0 ] || die "要用 root 执行"
[ -f /etc/openwrt_release ] || die "这不是 OpenWrt"
[ -f /usr/lib/rpcd/ucode.so ] || die "缺 rpcd-mod-ucode（装了 LuCI 一般就有）：apk add rpcd-mod-ucode 或 opkg install rpcd-mod-ucode"
for m in fs uci; do
	[ -f /usr/lib/ucode/$m.so ] || die "缺 ucode-mod-$m：apk add ucode-mod-$m 或 opkg install ucode-mod-$m"
done
command -v nft >/dev/null || die "缺 nftables（OpenWrt 22.03 起默认就有）"
command -v crontab >/dev/null || die "缺 crontab（busybox 的 crond）"

mkdir -p /etc/homectl /tmp/homectl
chmod 700 /tmp/homectl
chmod 700 /etc/homectl
# 改 crontab 之前先留一份，卸载说明里有恢复办法
crontab -l > /etc/homectl/crontab.before-install 2>/dev/null || true

say "安装 $VER 的文件"
: > /etc/homectl/files.list
( cd files && find . -type f ) | while read -r f; do
	dst="/${f#./}"
	if [ "$dst" = /etc/config/homectl ] && [ -f "$dst" ]; then
		say "保留已有的 /etc/config/homectl"
		continue
	fi
	mkdir -p "$(dirname "$dst")"
	cp "files/$f" "$dst"
	echo "$dst" >> /etc/homectl/files.list
done
cp uninstall.sh /usr/libexec/homectl/uninstall.sh
echo /usr/libexec/homectl/uninstall.sh >> /etc/homectl/files.list
chmod 755 /etc/init.d/homectl /etc/init.d/homectl-gateway /usr/libexec/homectl/*
echo "$VER" > /etc/homectl/version

/etc/init.d/homectl enable
/etc/init.d/homectl-gateway enable
/etc/init.d/homectl start || die "启动失败，日志：logread -e homectl"
# 让 rpcd 读入新插件和 ACL：SIGHUP 让 rpcd 带着会话重新启动，已登录的 LuCI / App 不会被踢掉
rpcd_reload() {
	/etc/init.d/rpcd reload 2>/dev/null
	for i in 1 2 3 4 5; do sleep 1; ubus list "$1" >/dev/null 2>&1 && return 0; done
	# 没有 procd 管着 rpcd 时（比如测试容器）直接发信号
	kill -HUP $(pidof rpcd) 2>/dev/null
	for i in 1 2 3 4 5; do sleep 1; ubus list "$1" >/dev/null 2>&1 && return 0; done
	return 1
}
rpcd_reload homectl || die "rpcd 没有加载插件，试试 /etc/init.d/rpcd restart"
say "完成。在 App 里下拉刷新或重新打开即可看到进阶功能。卸载：sh /usr/libexec/homectl/uninstall.sh"
