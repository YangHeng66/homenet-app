#!/bin/sh
# 订阅管理和远程通道的集成测试。和 integration.sh 互不依赖，各用一个容器并行跑。
sed -n '1,/^# ---------- 安装/p' /src/router-plugin/test/integration.sh > /tmp/prep.sh
. /tmp/prep.sh
VER=$(cat /src/router-plugin/VERSION)
cd /tmp && tar xzf /src/router-plugin/dist/homectl-$VER.tar.gz && cd /
sh /tmp/homectl-$VER/install.sh >/dev/null || exit 1
mkdir -p /etc/nikki/run
touch /etc/config/nikki

# ---------- 订阅 ----------
cat > /usr/bin/curl <<'EOF'
#!/bin/sh
# 订阅服务器 + 代理内核接口。good-* 返回内容，gone 返回 404，direct-only 只有 nobody（绕过代理）下得到
for u in "$@"; do :; done
case "$u" in
	*/good-a) echo 'proxies: [a]'; printf 200 >&2 ;;
	*/good-b) echo 'proxies: [b]'; printf 200 >&2 ;;
	*/b64) echo 'dmxlc3M6Ly94'; printf 200 >&2 ;;
	*/broken) echo 'proxies: [BROKEN]'; printf 200 >&2 ;;
	*/direct-only) if [ "$(id -u)" = 0 ]; then printf 000 >&2; exit 7; fi; echo 'proxies: [d]'; printf 200 >&2 ;;
	*/rules) printf '{"rules":[{"type":"Match","payload":"","proxy":"出口"}]}\n@@HTTP@@200' ;;
	*/delay*) [ -f /tmp/nodes-down ] && printf '{}\n@@HTTP@@504' || printf '{"delay":9}\n@@HTTP@@200' ;;
	*) printf 404 >&2 ;;
esac
EOF
printf '#!/bin/sh\ngrep -q "^proxies" "$3"\n' > /usr/bin/yq
printf '#!/bin/sh\ngrep -q BROKEN "$2/config.yaml" && { echo "level=error msg=\\"bad proxy\\""; exit 1; }; exit 0\n' > /usr/bin/mihomo
chmod +x /usr/bin/curl /usr/bin/yq /usr/bin/mihomo
[ -f /etc/init.d/nikki ] || printf '#!/bin/sh\n' > /etc/init.d/nikki
printf '#!/bin/sh\necho "$@" >> /tmp/nikki-calls\n' > /etc/init.d/nikki; chmod +x /etc/init.d/nikki
uci -q get nikki.config >/dev/null || uci set nikki.config=config
uci set nikki.config.profile='file:old.yaml'; uci commit nikki
check "没有控制接口时不给用（切完没法验证）" 'jget "$(call info)" @.data.limits.subs | grep -q 控制接口'
uci set nikki.mixin=mixin; uci set nikki.mixin.api_listen='[::]:9090'; uci commit nikki
: > /tmp/nikki-calls
waitjob() { for i in $(seq 1 25); do s=$(call subs); [ "$(jget "$s" @.data.job.running)" = true ] || return 0; sleep 1; done; return 1; }
restarts() { grep -c restart /tmp/nikki-calls; }

check "info 报 subs" 'call info | grep -q "\"subs\""'
check "不确认就不动" '[ "$(jget "$(call sub_use "{\"url\":\"https://s.example/t0k3n/good-a\"}")" @.code)" = need_confirm ]'
check "地址里带引号被拒" '[ "$(jget "$(call sub_use "{\"url\":\"https://s.example/a'"'"'b\",\"confirm\":true}")" @.code)" = bad_arg ]'
check "file:// 被拒" '[ "$(jget "$(call sub_use "{\"url\":\"file:///etc/shadow\",\"confirm\":true}")" @.code)" = bad_arg ]'
r=$(call sub_use '{"name":"家宽","url":"https://s.example/t0k3n/good-a","confirm":true}'); waitjob
A=$(uci -q get nikki.config.profile | sed 's/^subscription://')
check "新增并切过去（$r / $s）" '[ "$(jget "$s" @.data.job.ok)" = true ] && [ "$(uci -q get "nikki.$A.name")" = 家宽 ] && grep -q "\[a\]" "/etc/nikki/subscriptions/$A.yaml"'
check "重启了一次 nikki" '[ "$(restarts)" = 1 ]'
check "列表不泄露完整地址" '! echo "$s" | grep -q t0k3n && jget "$s" "@.data.list[0].url" | grep -q "s.example/…"'
check "任务文件读完就删" '[ ! -e /tmp/homectl/sub-job.json ] && ! ls -d /tmp/homectl-sub.* 2>/dev/null'
call sub_use "{\"id\":\"$A\",\"confirm\":true}" >/dev/null; waitjob
check "内容没变不重启" '[ "$(restarts)" = 1 ] && [ "$(jget "$s" @.data.job.changed)" = false ]'
call sub_use "{\"id\":\"$A\",\"url\":\"https://s.example/t0k3n/gone\",\"confirm\":true}" >/dev/null; waitjob
check "新地址 404：报原因，旧地址不动（$s）" 'jget "$s" @.data.job.err | grep -q 404 && uci -q get "nikki.$A.url" | grep -q good-a && [ "$(restarts)" = 1 ]'
call sub_use '{"name":"x","url":"https://s.example/b64","confirm":true}' >/dev/null; waitjob
check "base64 订阅报格式不对" 'jget "$s" @.data.job.err | grep -q "不是 Clash"'
call sub_use '{"name":"x","url":"https://s.example/broken","confirm":true}' >/dev/null; waitjob
check "内核校验不通过，带上原因" 'jget "$s" @.data.job.err | grep -q "bad proxy" && [ "$(restarts)" = 1 ]'
touch /tmp/nodes-down
echo "{\"id\":\"$A\",\"url\":\"https://s.example/t0k3n/good-b\"}" > /tmp/homectl/sub-job.json
HOMECTL_VERIFY_SECS=4 /usr/libexec/homectl/sub-job; rm -f /tmp/nodes-down; s=$(call subs)
check "切完节点不通：退回旧地址和旧文件，再重启（$s）" 'jget "$s" @.data.job.err | grep -q 已退回 && uci -q get "nikki.$A.url" | grep -q good-a && grep -q "\[a\]" "/etc/nikki/subscriptions/$A.yaml" && [ "$(restarts)" = 3 ]'
call sub_use '{"name":"备用","url":"https://s.example/direct-only","confirm":true}' >/dev/null; waitjob
B=$(uci -q get nikki.config.profile | sed 's/^subscription://')
check "代理不通时用 nobody 直连下载（$s）" '[ "$B" != "$A" ] && grep -q "\[d\]" "/etc/nikki/subscriptions/$B.yaml"'
check "正在用的不能删" '[ "$(jget "$(call sub_del "{\"id\":\"$B\"}")" @.ok)" = false ]'
check "删掉不用的" '[ "$(jget "$(call sub_del "{\"id\":\"$A\"}")" @.ok)" = true ] && [ ! -e "/etc/nikki/subscriptions/$A.yaml" ]'
r=$(call task_save '{"name":"更新订阅","cron":"0 4 * * *","action":"sub_update","enabled":true}'); tid=$(jget "$r" @.data.id)
uci set "nikki.$B.url=https://s.example/t0k3n/good-b"; uci commit nikki; n=$(restarts)
/usr/libexec/homectl/run-task "$tid"
check "定时任务更新整份订阅" 'grep -q "\[b\]" "/etc/nikki/subscriptions/$B.yaml" && [ "$(restarts)" = $((n + 1)) ]'
call task_del "{\"id\":\"$tid\"}" >/dev/null

# ---------- 出口核对带上代理账号 ----------
uci set nikki.mixin.mixed_port=7890; uci set nikki.mixin.authentication=1
uci set nikki.auth1=authentication; uci set nikki.auth1.enabled=1; uci set nikki.auth1.username=u; uci set nikki.auth1.password='p"1\2'; uci commit nikki
call exit_start '{"url":"https://example.com/ip"}' >/dev/null; sleep 1
check "代理账号写进 0600 的文件，引号和反斜杠转义" '[ "$(cat /tmp/homectl/proxy.curl)" = "proxy-user = \"u:p\\\"1\\\\2\"" ] && [ "$(ls -l /tmp/homectl/proxy.curl | cut -c1-10)" = -rw------- ]'
uci set nikki.mixin.authentication=0; uci commit nikki
call exit_start '{"url":"https://example.com/ip"}' >/dev/null
check "没开认证时不带" '[ ! -s /tmp/homectl/proxy.curl ]'

# ---------- 远程通道 ----------
check "没配时 info 说明原因" 'jget "$(call info)" "@.data.limits.gateway" | grep -q 远程通道'
check "没配时 init 脚本安静退出" '/etc/init.d/homectl-gateway start'
uci set homectl.gateway=gateway; uci set homectl.gateway.enabled=1; uci set homectl.gateway.url=https://gw.example/hn; uci set homectl.gateway.key=abc; uci commit homectl
check "配好后 App 能拿到地址和密钥" '[ "$(jget "$(call gateway)" @.data.url)" = https://gw.example/hn ] && call info | grep -q "\"gateway\""'

echo "subs: $PASS 通过，$FAIL 失败"
[ $FAIL = 0 ]
