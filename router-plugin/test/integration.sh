#!/bin/sh
# 集成测试：在干净的 OpenWrt 容器里按 README 的步骤安装插件，经 ubus 调方法，检查 nft / uci / cron，最后卸载。
# 容器里没有真实的局域网：br-lan 只写在配置里（nft 允许不存在的网卡名），假 arp 表当在线设备，手工往计数集合里塞字节数。
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); }
no() { FAIL=$((FAIL + 1)); echo "✗ $*"; }
check() { if eval "$2"; then ok; else no "$1"; fi; }
call() { ubus call homectl "$1" "${2:-{\}}" 2>&1; }
jget() { jsonfilter -s "$1" -e "$2" 2>/dev/null; }

# ---------- 准备一台“路由器” ----------
mkdir -p /var/run/ubus /var/lock /etc/crontabs
cat > /etc/config/network <<'EOF'
config interface 'lan'
	option device 'br-lan'
	option proto 'static'
	option ipaddr '192.168.1.1/24'

config interface 'wan'
	option device 'eth0'
	option proto 'dhcp'
EOF
cat > /etc/config/firewall <<'EOF'
config defaults
	option input 'REJECT'
EOF
# busybox 的 ip 不能建 dummy 网卡、加静态邻居：br-lan 只在配置里出现，arp 表用假文件
cat > /tmp/fake_arp <<'EOF'
IP address       HW type     Flags       HW address            Mask     Device
192.168.1.20     0x1         0x2         aa:bb:cc:00:00:20     *        br-lan
192.168.1.21     0x1         0x2         aa:bb:cc:00:00:21     *        br-lan
172.17.0.1       0x1         0x2         02:42:00:00:00:01     *        eth0
EOF
export HOMECTL_ARP=/tmp/fake_arp
echo '0 3 * * * /bin/true # 用户自己的任务' | crontab -
ubusd & sleep 1
rpcd & sleep 1

# ---------- 安装 ----------
# 按 README 的步骤：解压安装包、执行 install.sh（包由 scripts/build-router-plugin.mjs 先打好）
cd /tmp && rm -rf homectl-* && tar xzf /src/router-plugin/dist/homectl-$(cat /src/router-plugin/VERSION).tar.gz && cd /
out=$(sh /tmp/homectl-$(cat /src/router-plugin/VERSION)/install.sh 2>&1); rc=$?
check "安装成功（$out）" '[ $rc = 0 ]'
check "VERSION 和 core.uc 一致" '[ "$(jget "$(call info)" @.data.version)" = "$(cat /src/router-plugin/VERSION)" ]'
check "建了 nft 表" 'nft list table inet homectl >/dev/null 2>&1'
check "LAN 网段取自 network.lan" 'nft list chain inet homectl lan_in | grep -q "192.168.1.0/24"'
check "cron 里登记了 tick" 'crontab -l | grep -q "/usr/libexec/homectl/tick #homectl"'
check "用户自己的 cron 行还在" 'crontab -l | grep -q "用户自己的任务"'
check "安装前的 crontab 留了一份" 'grep -q "用户自己的任务" /etc/homectl/crontab.before-install'
check "运行目录 /tmp/homectl 里没有安装包的文件、权限 700" '[ ! -e /tmp/homectl/install.sh ] && [ "$(ls -ld /tmp/homectl | cut -c1-10)" = drwx------ ]'
check "已开机自启" 'ls /etc/rc.d/ | grep -q homectl'

info=$(call info)
check "info 报 client-note" 'echo "$info" | grep -q client-note'
check "没装 nikki 时不报 client-policy 并说明原因" '! jget "$info" "@.data.features[*]" | grep -q client-policy && jget "$info" "@.data.limits[\"client-policy\"]" | grep -q nikki'

# ---------- 备注 ----------
r=$(call client_set '{"mac":"aa-bb-cc-00-00-20","note":"客厅电视"}')
check "设中文备注（$r）" '[ "$(jget "$r" @.ok)" = true ]'
check "备注写进 uci" 'uci -q get homectl.c_aabbcc000020.note | grep -q 客厅电视'
r=$(call client_set '{"mac":"AA:BB:CC:00:00:20","note":"a\"b"}')
check "带引号的备注被拒" '[ "$(jget "$r" @.code)" = bad_arg ]'
r=$(call client_set '{"mac":"zz"}')
check "非法 MAC 被拒" '[ "$(jget "$r" @.code)" = bad_arg ]'
r=$(call clients)
check "clients 列出 arp 里的设备和备注" 'jget "$r" "@.data.list[@.mac=\"AA:BB:CC:00:00:20\"].note" | grep -q 客厅电视 && jget "$r" "@.data.list[@.mac=\"AA:BB:CC:00:00:21\"].policy" | grep -q rule'

# ---------- 限速、暂停 ----------
r=$(call client_set '{"mac":"AA:BB:CC:00:00:21","limit_down":8000,"limit_up":2000}')
check "设限速（$r）" '[ "$(jget "$r" @.ok)" = true ]'
check "下行限速按 IP" 'nft list chain inet homectl ctl_down | grep -q "ip daddr 192.168.1.21 limit rate over 1000 kbytes/second"'
check "上行限速按 MAC" 'nft list chain inet homectl ctl_up | grep -q "ether saddr aa:bb:cc:00:00:21 limit rate over 250 kbytes/second"'
r=$(call client_set '{"mac":"AA:BB:CC:00:00:21","limit_down":10}')
check "低于 64 kbit/s 被拒" '[ "$(jget "$r" @.code)" = bad_arg ]'
r=$(call client_set '{"mac":"AA:BB:CC:00:00:21","blocked":true}')
check "暂停进集合" 'nft list set inet homectl blocked | grep -q aa:bb:cc:00:00:21'
check "改设置时限速规则还在" 'nft list chain inet homectl ctl_down | grep -q 192.168.1.21'
r=$(call client_set '{"mac":"AA:BB:CC:00:00:21","blocked":false,"limit_down":0,"limit_up":0}')
check "取消暂停和限速" '! nft list set inet homectl blocked | grep -q aa:bb && ! nft list chain inet homectl ctl_down | grep -q 192.168.1.21'
check "全是默认值时删掉 uci 段" '! uci -q get homectl.c_aabbcc000021'

# ---------- 暂停本机：到点自动恢复 ----------
r=$(call client_set '{"mac":"AA:BB:CC:00:00:20","blocked":true,"revert_secs":30}')
id=$(jget "$r" @.data.txn.id)
check "暂停本机返回事务（$r）" '[ -n "$id" ]'
r2=$(call client_set '{"mac":"AA:BB:CC:00:00:21","blocked":true,"revert_secs":30}')
check "同时只能有一项待确认" '[ "$(jget "$r2" @.code)" = busy ]'
check "后台起了恢复计时" 'pgrep -f "txn-expire $id" >/dev/null'
/usr/libexec/homectl/txn-expire "$id"
check "到点后自动恢复" '! nft list set inet homectl blocked | grep -q aa:bb:cc:00:00:20 && [ ! -f /tmp/homectl/txn.json ]'
check "自动恢复记进日志" 'jget "$(call log)" "@.data[0].status" | grep -q rb'
r=$(call client_set '{"mac":"AA:BB:CC:00:00:20","blocked":true,"revert_secs":30}')
id=$(jget "$r" @.data.txn.id)
r=$(call txn_confirm "{\"id\":\"$id\"}")
check "确认后保持暂停" '[ "$(jget "$r" @.ok)" = true ] && nft list set inet homectl blocked | grep -q aa:bb:cc:00:00:20'
/usr/libexec/homectl/txn-expire "$id"
check "确认过的事务到点不再恢复" 'nft list set inet homectl blocked | grep -q aa:bb:cc:00:00:20'
call client_set '{"mac":"AA:BB:CC:00:00:20","blocked":false}' >/dev/null
r=$(call client_set '{"mac":"AA:BB:CC:00:00:20","blocked":false,"revert_secs":30}')
check "revert_secs 只能配暂停" '[ "$(jget "$r" @.code)" = bad_arg ]'

# ---------- 分流：直连（假装装了 nikki） ----------
r=$(call client_set '{"mac":"AA:BB:CC:00:00:21","policy":"direct"}')
check "没有 nikki 时直连报不支持" '[ "$(jget "$r" @.code)" = unsupported ]'
printf '#!/bin/sh\n' > /etc/init.d/nikki && chmod +x /etc/init.d/nikki
printf "config proxy 'proxy'\n\toption enabled '1'\n\tlist bypass_dscp '4'\n" > /etc/config/nikki
r=$(call client_set '{"mac":"AA:BB:CC:00:00:21","policy":"direct"}')
check "直连打上 nikki 的绕过 DSCP（$r）" 'nft list chain inet homectl ctl_up | grep -q "ether saddr @direct ip dscp set 0x04" && nft list set inet homectl direct | grep -q aa:bb:cc:00:00:21'
r=$(call client_set '{"mac":"AA:BB:CC:00:00:21","policy":"proxy"}')
check "全部走代理暂不支持" '[ "$(jget "$r" @.code)" = unsupported ]'

# ---------- 速率和今日用量 ----------
nft add element inet homectl down4 '{ 192.168.1.21 counter packets 10 bytes 1000000 }'
/usr/libexec/homectl/tick
nft delete element inet homectl down4 '{ 192.168.1.21 }'
nft add element inet homectl down4 '{ 192.168.1.21 counter packets 20 bytes 3000000 }'
/usr/libexec/homectl/tick
check "tick 累加今日用量" '[ "$(jsonfilter -i /tmp/homectl/today.json -e "@.today[\"AA:BB:CC:00:00:21\"].down")" = 2000000 ]'
# 插件间隔不到 1.5 秒时沿用上次的速率，先等一会儿让这次调用成为新的基线
sleep 2; call clients >/dev/null; sleep 2
nft delete element inet homectl down4 '{ 192.168.1.21 }'
nft add element inet homectl down4 '{ 192.168.1.21 counter packets 30 bytes 7000000 }'
r=$(call clients)
d=$(jget "$r" "@.data.list[@.mac=\"AA:BB:CC:00:00:21\"].rate.down")
check "clients 给出速率（$d $(jget "$r" "@.data.list[@.mac=\"AA:BB:CC:00:00:21\"]")）" '[ -n "$d" ] && [ "$d" -gt 1000000 ] && [ "$d" -lt 2100000 ]'
check "今日用量含上次 tick 之后的增量" '[ "$(jget "$r" "@.data.list[@.mac=\"AA:BB:CC:00:00:21\"].today.down")" = 6000000 ]'
nft delete table inet homectl
/usr/libexec/homectl/tick
check "表被删掉后 tick 重建" 'nft list chain inet homectl ctl_up | grep -q "dscp set 0x04"'

# ---------- 流量日历、历史、断线、告警 ----------
info=$(call info)
check "info 报 usage / history / wan-events / alerts" 'for f in usage history wan-events alerts; do jget "$info" "@.data.features[*]" | grep -qx "$f" || exit 1; done'
check "路由器读不了 F50 温度时说明原因" '[ -n "$(jget "$info" "@.data.limits[\"alert-temp\"]")" ]'
r=$(call usage_set '{"quota_mb":1,"reset_day":1}')
check "设套餐（$r）" '[ "$(jget "$r" @.data.quota_mb)" = 1 ]'
r=$(call usage_set '{"quota_mb":1,"reset_day":40}')
check "重置日超范围被拒" '[ "$(jget "$r" @.code)" = bad_arg ]'
/usr/libexec/homectl/tick
gw=$(ip route | awk '/default/ {print $3}')
i=0; while [ $i -lt 20 ]; do ping -c 1 -W 1 -s 60000 "$gw" >/dev/null 2>&1; i=$((i + 1)); done
sleep 1
/usr/libexec/homectl/tick
r=$(call usage)
today=$(jget "$r" "@.data.daily[-1]")
check "今天的 WAN 用量（$today）" '[ -n "$today" ] && [ "$today" -gt 1000000 ]'
check "本期已用含今天" '[ "$(jget "$r" @.data.cycle_used)" -ge "$today" ]'
check "daily 长度等于今天几号" '[ "$(jsonfilter -s "$r" -e "@.data.daily[*]" | wc -l)" = "$(date +%-d)" ]'
check "超过套餐 80% 出告警" 'jget "$(call alerts)" "@.data[0].title" | grep -q "月流量已用"'
check "告警也写进操作记录" 'jget "$(call log)" "@.data[*].action" | grep -q "告警：月流量"'
/usr/libexec/homectl/tick
check "同一期不重复告警" '[ "$(jsonfilter -s "$(call alerts)" -e "@.data[*].id" | wc -l)" = 1 ]'
r=$(call usage_set '{"quota_mb":1000000,"reset_day":1,"day_mb":1}')
check "设每日限额（$r）" '[ "$(jget "$r" @.data.day_mb)" = 1 ] && [ "$(jget "$(call usage)" @.data.day_mb)" = 1 ]'
/usr/libexec/homectl/tick
check "今天用满每日限额出告警" 'jget "$(call alerts)" "@.data[*].title" | grep -q "已到每日限额"'
check "门限 80% 那条也出了" 'jget "$(call alerts)" "@.data[*].title" | grep -q "今天的流量已用"'
r=$(call usage_set '{"quota_mb":1,"reset_day":1}')
check "不传 day_mb 时保留原来的每日限额" '[ "$(jget "$(call usage)" @.data.day_mb)" = 1 ]'
call alerts_read >/dev/null
check "全部标为已读" '[ "$(jget "$(call alerts)" "@.data[0].unread")" = false ]'
call usage_set '{"quota_mb":1,"reset_day":1,"day_mb":0}' >/dev/null
h=$(call history '{"range":"h"}')
check "1 小时历史 60 个点、最后一点有速率" '[ "$(jsonfilter -s "$h" -e "@.data.down[*]" | wc -l)" = 60 ] && [ "$(jget "$h" "@.data.down[59]")" -gt 0 ]'
check "24 小时历史 48 个点" '[ "$(jsonfilter -s "$(call history "{\"range\":\"d\"}")" -e "@.data.down[*]" | wc -l)" = 48 ]'
check "历史范围只能 h/d" '[ "$(jget "$(call history "{\"range\":\"x\"}")" @.code)" = bad_arg ]'
for i in 1 2 3; do ACTION=ifdown INTERFACE=wan sh /etc/hotplug.d/iface/95-homectl; done
ACTION=ifdown INTERFACE=lan sh /etc/hotplug.d/iface/95-homectl
ACTION=ifup INTERFACE=wan sh /etc/hotplug.d/iface/95-homectl
check "只记 WAN 的断开" '[ "$(jsonfilter -s "$(call wan_events)" -e "@.data[*]" | wc -l)" = 3 ]'
r=$(call thresholds_set '{"wan":3,"webhook":"https://ntfy.example/homenet"}')
check "设告警门限和推送地址（$r）" '[ "$(jget "$r" @.data.wan)" = 3 ] && uci -q get homectl.alerts.webhook | grep -q ntfy'
r=$(call thresholds_set '{"webhook":"https://x/$(reboot)"}')
check "带 shell 字符的推送地址被拒" '[ "$(jget "$r" @.code)" = bad_arg ]'
r=$(call thresholds_set '{"webhook":""}')
check "清空推送地址" '! uci -q get homectl.alerts.webhook'
/usr/libexec/homectl/tick
check "WAN 断线到门限出告警" 'jget "$(call alerts)" "@.data[0].title" | grep -q "断开 3 次"'

# ---------- 配置备份 ----------
r=$(call backup_create)
bid=$(jget "$r" @.data.id)
check "立即备份（$r）" 'echo "$bid" | grep -q "^backup-.*\.tar\.gz$" && [ -f "/etc/homectl/backups/$bid" ]'
r=$(call backup_read "{\"id\":\"$bid\",\"offset\":0}")
size=$(wc -c < "/etc/homectl/backups/$bid" | tr -d " ")
check "分块读出来和文件一样大（$size）" '[ "$(jget "$r" @.data.size)" = "$size" ] && [ "$(jget "$r" @.data.eof)" = true ] && [ "$(echo "$r" | ucode -l fs -e "print(length(b64dec(json(fs.stdin.read(\"all\")).data.data)))")" = "$size" ]'
check "备份 id 不能带路径" '[ "$(jget "$(call backup_read "{\"id\":\"../../etc/shadow\",\"offset\":0}")" @.code)" = bad_arg ]'
uci set homectl.main.restore_probe=after && uci commit homectl
# /sbin/reboot 是指向 busybox 的链接，先删掉链接再放假的，免得写坏 busybox
rm -f /sbin/reboot && printf '#!/bin/sh\ntouch /tmp/rebooted\n' > /sbin/reboot && chmod +x /sbin/reboot
r=$(call backup_restore "{\"id\":\"$bid\"}")
check "恢复前先自动备份当前配置（$r）" 'jget "$r" @.data.before | grep -q "^auto-"'
sleep 4
check "恢复后配置回到备份时的样子" '! uci -q get homectl.main.restore_probe'
check "恢复后重启路由器" '[ -f /tmp/rebooted ]'
r=$(call backup_delete "{\"id\":\"$bid\"}")
check "删除备份" '[ ! -f "/etc/homectl/backups/$bid" ]'

# ---------- 网口和系统开关 ----------
info=$(call info)
check "没有 ethtool 时说明原因" 'jget "$info" "@.data.limits.eee" | grep -q ethtool'
check "没有指示灯时说明原因" '[ -n "$(jget "$info" "@.data.limits[\"router-led\"]")" ]'
r=$(call port_set '{"key":"eee_off","on":true}')
check "没有 ethtool 时不能关 EEE" '[ "$(jget "$r" @.code)" = unsupported ]'
r=$(call port_set '{"key":"ssh_lan_only","on":true}')
check "SSH 只允许内网（$r）" '[ "$(uci -q get dropbear.main.Interface)" = lan ] && [ "$(jget "$r" @.data.ssh_lan_only)" = true ]'
call port_set '{"key":"ssh_lan_only","on":false}' >/dev/null
check "SSH 恢复监听所有接口" '! uci -q get dropbear.main.Interface'
r=$(call port_set '{"key":"wan_watchdog","on":true}')
check "打开 WAN 看门狗" '[ "$(jget "$r" @.data.wan_watchdog)" = true ]'
(crontab -l; echo '* * * * * /usr/sbin/wan-watchdog.sh') | crontab -
check "已有别的看门狗时说明原因" 'jget "$(call info)" "@.data.limits[\"port-watchdog\"]" | grep -q wan-watchdog.sh'
r=$(call port_set '{"key":"wan_watchdog","on":true}')
check "已有别的看门狗时不能再打开" '[ "$(jget "$r" @.code)" = unsupported ]'
r=$(call port_set '{"key":"wan_watchdog","on":false}')
check "但可以关掉" '[ "$(jget "$r" @.data.wan_watchdog)" = false ]'
crontab -l | grep -v wan-watchdog.sh | crontab -
/usr/libexec/homectl/tick
check "看门狗开着时 tick 正常（没有误重置）" '! jget "$(call log)" "@.data[*].action" | grep -q "看门狗重置"'

# ---------- 经路由器核对出口 ----------
check "没有 curl 时说明原因" 'jget "$(call info)" "@.data.limits[\"exit-check\"]" | grep -q curl'
# 容器里没有 curl 和代理：放一个假 curl，按参数把核对结果写到 -o 指定的文件
cat > /usr/bin/curl <<'EOF'
#!/bin/sh
out=; while [ $# -gt 0 ]; do [ "$1" = -o ] && { out=$2; shift; }; [ "$1" = -x ] && echo "$2" > /tmp/curl-proxy; shift; done
printf 'fl=1\nip=203.0.113.24\nloc=US\n' > "$out"; printf 200
EOF
chmod +x /usr/bin/curl
printf "\nconfig mixin 'mixin'\n\toption mixed_port '7890'\n" >> /etc/config/nikki
check "装了 curl、读到 mixed 端口后可用" 'jget "$(call info)" "@.data.features[*]" | grep -qx exit-check'
r=$(call exit_start '{"url":"https://example.com/cdn-cgi/trace"}')
eid=$(jget "$r" @.data.id)
sleep 1
r=$(call exit_result "{\"id\":\"$eid\"}")
check "经代理核对出口（$r）" '[ "$(jget "$r" @.data.done)" = true ] && [ "$(jget "$r" @.data.code)" = 200 ] && jget "$r" @.data.body | grep -q 203.0.113.24'
check "走的是 nikki 的 mixed 端口" 'grep -q "http://127.0.0.1:7890" /tmp/curl-proxy'
check "核对地址带 shell 字符被拒" '[ "$(jget "$(call exit_start "{\"url\":\"https://x/\$(id)\"}")" @.code)" = bad_arg ]'
r=$(call exit_set '{"url":"https://example.com/cdn-cgi/trace","expect":"203.0.113.24"}')
check "写入路由器核对出口的配置" '[ "$(uci -q get homectl.exit.expect)" = 203.0.113.24 ]'
check "期望出口不是 IP 被拒" '[ "$(jget "$(call exit_set "{\"url\":\"https://e.com/\",\"expect\":\"abc\"}")" @.code)" = bad_arg ]'

# ---------- 我的规则、全部代理、场景、定时任务 ----------
# 假的代理内核接口：curl 不带 -o 时当作 mihomo 控制接口调用，记下方法和路径，回 204
cat > /usr/bin/curl <<'EOF'
#!/bin/sh
out=; m=GET; url=
while [ $# -gt 0 ]; do
	case "$1" in -o) out=$2; shift ;; -X) m=$2; shift ;; -x) echo "$2" > /tmp/curl-proxy; shift ;; -H|-w|-m|--data-raw) shift ;; http*) url=$1 ;; esac
	shift
done
if [ -n "$out" ]; then printf 'fl=1\nip=203.0.113.24\nloc=US\n' > "$out"; printf 200; exit 0; fi
echo "$m $url" >> /tmp/curl.log
printf '{}\n@@HTTP@@204'
EOF
chmod +x /usr/bin/curl
printf '#!/bin/sh\necho "$@" >> /tmp/nikki-calls\n' > /etc/init.d/nikki && chmod +x /etc/init.d/nikki
cat > /etc/config/nikki <<'EOF'
config config 'config'
	option enabled '1'

config proxy 'proxy'
	option enabled '1'
	list bypass_dscp '4'

config mixin 'mixin'
	option mixed_port '7890'
	option api_listen '[::]:9090'
	option api_secret 'test-secret'
	option rule '0'
	option rule_provider '0'

config rule 'user_rule'
	option enabled '1'
	option type 'DOMAIN'
	option matcher 'mine.example'
	option node 'DIRECT'
EOF
mkdir -p /etc/nikki/run
info=$(call info)
check "info 报 my-rules / scenes / tasks" 'for f in my-rules scenes tasks; do jget "$info" "@.data.features[*]" | grep -qx "$f" || exit 1; done'

r=$(call rule_add '{"domain":"https://Example.com/x","target":"🎨 G1"}')
check "加规则：域名规整，第一次要写进代理配置（$r）" '[ "$(jget "$r" @.data.domain)" = example.com ] && [ "$(jget "$r" @.data.pending)" = true ]'
pid=$(ucode -e "print(require('homectl.core').provider_id('🎨 G1'))")
check "规则集文件在 nikki 的工作目录里" 'grep -qx "DOMAIN-SUFFIX,example.com" "/etc/nikki/run/homectl/$pid.list"'
check "目标带逗号被拒" '[ "$(jget "$(call rule_add "{\"domain\":\"a.com\",\"target\":\"a,b\"}")" @.code)" = bad_arg ]'
check "不确认不重启 nikki" '[ "$(jget "$(call rules_apply "{}")" @.code)" = need_confirm ]'
r=$(call rules_apply '{"confirm":true}')
sleep 2
check "写进 nikki 配置（$r）" '[ "$(uci -q get nikki.mixin.rule)" = 1 ] && [ "$(uci -q get nikki.mixin.rule_provider)" = 1 ] && [ "$(uci -q get "nikki.homectl_q_${pid#homectl_}.node")" = "🎨 G1" ]'
check "我们的规则排在用户自己的规则前面" '[ "$(uci show nikki | grep "=rule$" | head -1 | cut -d= -f1)" = "nikki.homectl_q_${pid#homectl_}" ]'
check "用户自己的规则还在" '[ "$(uci -q get nikki.user_rule.matcher)" = mine.example ]'
check "重启了 nikki" 'grep -q restart /tmp/nikki-calls'
r=$(call rule_add '{"domain":"other.com","target":"🎨 G1"}')
check "同一个分组再加规则不用重启，热加载规则集（$r）" '[ "$(jget "$r" @.data.pending)" = false ] && grep -q "PUT http://127.0.0.1:9090/providers/rules/$pid" /tmp/curl.log'
check "热加载时密钥不在命令行里" '! grep -q test-secret /tmp/curl.log'
r=$(call rule_add '{"domain":"x.com","target":"G2"}')
check "新的目标分组要再写一次配置" '[ "$(jget "$r" @.data.pending)" = true ]'
r=$(call rule_del '{"domain":"x.com"}')
check "删掉后又不需要了" '[ "$(jget "$r" @.data.pending)" = false ]'
check "规则列表" '[ "$(jsonfilter -s "$(call rules)" -e "@.data.list[*].domain" | wc -l)" = 2 ]'

r=$(call client_set '{"mac":"AA:BB:CC:00:00:21","policy":"proxy"}')
check "第一次设全部代理要给分组" '[ "$(jget "$r" @.code)" = bad_arg ]'
r=$(call client_set '{"mac":"AA:BB:CC:00:00:21","policy":"proxy","proxy_group":"Proxy"}')
check "全部代理：按源地址进规则集（$r）" 'grep -qx "SRC-IP-CIDR,192.168.1.21/32" /etc/nikki/run/homectl/homectl_src_proxy.list && [ "$(jget "$r" @.data.rules_pending)" = true ]'
call rules_apply '{"confirm":true}' >/dev/null
check "全部代理的规则集排第一" '[ "$(uci show nikki | grep "=rule$" | head -1 | cut -d= -f1)" = nikki.homectl_q_src_proxy ]'
call client_set '{"mac":"AA:BB:CC:00:00:21","policy":"rule"}' >/dev/null
check "改回跟随规则后规则集变空" '[ ! -s /etc/nikki/run/homectl/homectl_src_proxy.list ]'

cat > /etc/config/wireless <<'EOF'
config wifi-device 'radio0'
	option band '2g'

config wifi-device 'radio1'
	option band '5g'
EOF
: > /tmp/curl.log
r=$(call scene_save '{"name":"专注","desc":"全局模式\n关 2.4G","icon":"spark","hazard":false,"steps":["mode:global","select:🎨 G1|节点 A","wifi:2g:off","block:AA:BB:CC:00:00:20:on"]}')
sid=$(jget "$r" @.data.id)
check "保存场景（$r）" 'echo "$sid" | grep -q "^s_"'
check "不认识的步骤被拒" '[ "$(jget "$(call scene_save "{\"name\":\"x\",\"steps\":[\"exec:reboot\"]}")" @.code)" = bad_arg ]'
r=$(call scene_apply "{\"id\":\"$sid\"}")
check "执行场景（$r）" '[ "$(jget "$r" @.ok)" = true ]'
check "切了模式和分组" 'grep -q "PATCH http://127.0.0.1:9090/configs" /tmp/curl.log && grep -q "PUT http://127.0.0.1:9090/proxies/%F0%9F%8E%A8%20G1" /tmp/curl.log'
check "关了 2.4G、没动 5G" '[ "$(uci -q get wireless.radio0.disabled)" = 1 ] && ! uci -q get wireless.radio1.disabled'
check "暂停了设备" 'nft list set inet homectl blocked | grep -q aa:bb:cc:00:00:20'
check "记下当前场景" '[ "$(jget "$(call scenes)" @.data.active)" = "$sid" ]'
call client_set '{"mac":"AA:BB:CC:00:00:20","blocked":false}' >/dev/null

r=$(call task_save "{\"name\":\"每天备份\",\"schedule\":\"每天 03:00\",\"cron\":\"0 3 * * *\",\"icon\":\"sync\",\"action\":\"backup\",\"enabled\":true}")
tid=$(jget "$r" @.data.id)
check "保存定时任务，写进 crontab（$r）" 'crontab -l | grep -q "^0 3 \* \* \* /usr/libexec/homectl/run-task $tid #homectl"'
check "tick 那行还在" 'crontab -l | grep -q "/usr/libexec/homectl/tick #homectl"'
check "cron 表达式带命令被拒" '[ "$(jget "$(call task_save "{\"name\":\"x\",\"cron\":\"0 3 * * * reboot\",\"action\":\"backup\"}")" @.code)" = bad_arg ]'
check "动作不在白名单被拒" '[ "$(jget "$(call task_save "{\"name\":\"x\",\"cron\":\"0 3 * * *\",\"action\":\"sh:x\"}")" @.code)" = bad_arg ]'
/usr/libexec/homectl/run-task "$tid"
check "到点执行：自动备份" 'ls /etc/homectl/backups | grep -q "^auto-"'
check "执行结果记进操作记录" 'jget "$(call log)" "@.data[0].action" | grep -q "每天备份"'
r=$(call task_save "{\"name\":\"切专注\",\"cron\":\"0 9 * * 1-5\",\"action\":\"scene:$sid\"}")
t2=$(jget "$r" @.data.id)
call task_enable "{\"id\":\"$tid\",\"on\":false}" >/dev/null
check "停用后 crontab 里没了" '! crontab -l | grep -q "run-task $tid"'
call scene_del "{\"id\":\"$sid\"}" >/dev/null
check "删场景时一起删掉切这个场景的任务" '! crontab -l | grep -q "run-task $t2" && [ -z "$(uci -q get homectl.$t2)" ]'
call task_del "{\"id\":\"$tid\"}" >/dev/null
check "删除任务" '[ "$(jsonfilter -s "$(call tasks)" -e "@.data[*].id" | wc -l)" = 0 ]'

# ---------- 日志、ACL ----------
r=$(call log_add '{"status":"ok","action":"测试","detail":"集成测试"}')
check "写日志" '[ "$(jget "$r" @.ok)" = true ] && jget "$(call log "{\"limit\":1}")" "@.data[0].action" | grep -q 测试'
r=$(call log_add '{"status":"x","action":"a","detail":""}')
check "非法日志被拒" '[ "$(jget "$r" @.code)" = bad_arg ]'
sid=$(jget "$(ubus call session login '{"username":"root","password":""}')" @.ubus_rpc_session)
acc=$(ubus call session access "{\"ubus_rpc_session\":\"$sid\",\"scope\":\"ubus\",\"object\":\"homectl\",\"function\":\"client_set\"}")
check "root 会话能调插件（ACL）" 'echo "$acc" | grep -q true'

# ---------- 卸载 ----------
out=$(sh /usr/libexec/homectl/uninstall.sh 2>&1)
check "卸载后表没了" '! nft list table inet homectl >/dev/null 2>&1'
check "卸载后 cron 行没了、用户的还在" '! crontab -l | grep -q homectl && crontab -l | grep -q 用户自己的任务'
check "卸载后插件文件没了" '[ ! -f /usr/share/rpcd/ucode/homectl.uc ] && [ ! -d /usr/share/ucode/homectl ] && [ ! -f /etc/init.d/homectl ]'
sleep 1
check "rpcd 不再提供 homectl" '! ubus list homectl >/dev/null 2>&1'
check "卸载时去掉 nikki 里的规则集段、留下用户自己的" '! uci show nikki | grep -q homectl_ && [ "$(uci -q get nikki.user_rule.matcher)" = mine.example ] && [ ! -d /etc/nikki/run/homectl ]'
check "默认保留设置" '[ "$(uci -q get homectl.usage.quota_mb)" = 1 ] && uci -q get homectl.rules.proxy_group'

echo "integration: $PASS 通过，$FAIL 失败"
[ $FAIL = 0 ]
