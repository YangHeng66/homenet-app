#!/bin/sh
# 端到端测试用的“路由器”：装好插件，起 uhttpd + ubus（和真路由器一样的 /ubus 接口），一直运行到容器被停掉。
# 由 scripts/router-test.mjs e2e 启动，App 的连接器从本机经映射端口访问。
sed -n '1,/^# ---------- 安装/p' /src/router-plugin/test/integration.sh > /tmp/prep.sh
. /tmp/prep.sh
printf 'homenet-e2e\nhomenet-e2e\n' | passwd root >/dev/null 2>&1
# 按 README 的步骤：解压安装包、执行 install.sh（包由 scripts/build-router-plugin.mjs 先打好）
cd /tmp && rm -rf homectl-* && tar xzf /src/router-plugin/dist/homectl-$(cat /src/router-plugin/VERSION).tar.gz && cd /
sh /tmp/homectl-$(cat /src/router-plugin/VERSION)/install.sh || exit 1
# 假装装了 nikki（好测“直连”“我的规则”），代理内核的接口和出口核对用假 curl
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
	option api_secret 'e2e'
EOF
mkdir -p /etc/nikki/run
cat > /etc/config/wireless <<'EOF'
config wifi-device 'radio0'
	option band '2g'
EOF
cat > /usr/bin/curl <<'EOF'
#!/bin/sh
out=; m=GET; url=
while [ $# -gt 0 ]; do
	case "$1" in -o) out=$2; shift ;; -X) m=$2; shift ;; -x|-H|-w|-m|--data-raw) shift ;; http*) url=$1 ;; esac
	shift
done
if [ -n "$out" ]; then printf 'fl=1\nip=203.0.113.24\nloc=US\n' > "$out"; printf 200; exit 0; fi
echo "$m $url" >> /tmp/curl.log
printf '{}\n@@HTTP@@204'
EOF
chmod +x /usr/bin/curl
nft add element inet homectl down4 '{ 192.168.1.20 counter packets 1 bytes 1000 }'
echo E2E-READY
exec uhttpd -f -p 0.0.0.0:80 -h /www -u /ubus
