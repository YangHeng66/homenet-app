#!/bin/sh
# 卸载 homectl：删 nft 表 inet homectl、去掉带 #homectl 标记的 cron 行、删除安装的文件。
# 默认保留设置（/etc/config/homectl）和数据（/etc/homectl），加 --purge 一起删。
say() { echo "[homectl] $*"; }
[ "$(id -u)" = 0 ] || { echo "要用 root 执行" >&2; exit 1; }

if [ -x /etc/init.d/homectl ]; then
	/etc/init.d/homectl stop
	/etc/init.d/homectl disable
fi
if [ -x /etc/init.d/homectl-gateway ]; then
	/etc/init.d/homectl-gateway stop
	/etc/init.d/homectl-gateway disable
fi
# 万一 init 脚本已经不在了，也把表和 cron 行清掉
nft delete table inet homectl 2>/dev/null
if crontab -l 2>/dev/null | grep -q '#homectl'; then
	crontab -l | grep -v '#homectl' | crontab -
fi
kill $(pgrep -f /usr/libexec/homectl/txn-expire) 2>/dev/null

# 去掉写进 nikki 的规则集段（名字以 homectl_ 开头）；不主动重启 nikki，免得断网
secs=$(uci -q show nikki 2>/dev/null | sed -n "s/^nikki\.\(homectl_[A-Za-z0-9_]*\)=\(rule\|rule_provider\)$/\1/p")
if [ -n "$secs" ]; then
	for s in $secs; do uci -q delete "nikki.$s"; done
	uci commit nikki
	say "已从 nikki 配置里去掉“我的规则”和“全部代理”的规则集，nikki 下次重启后生效（立刻生效：/etc/init.d/nikki restart，会断开经代理的连接几秒）"
fi
rm -rf /etc/nikki/run/homectl

if [ -f /etc/homectl/files.list ]; then
	while read -r f; do
		[ "$f" = /etc/config/homectl ] && [ "$1" != --purge ] && continue
		rm -f "$f"
	done < /etc/homectl/files.list
fi
rm -f /usr/libexec/homectl/uninstall.sh
rmdir /usr/libexec/homectl /usr/share/ucode/homectl 2>/dev/null
rm -rf /tmp/homectl
if [ "$1" = --purge ]; then
	rm -rf /etc/homectl /etc/homectl-gateway /etc/config/homectl
	say "设置和数据已删除"
else
	rm -f /etc/homectl/files.list /etc/homectl/version
	say "保留了设置 /etc/config/homectl 和数据 /etc/homectl（彻底删除：加 --purge）"
fi
/etc/init.d/rpcd reload 2>/dev/null
sleep 2
ubus list homectl >/dev/null 2>&1 && kill -HUP $(pidof rpcd) 2>/dev/null
say "已卸载"
