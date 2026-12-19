# HomeNet 路由器插件 homectl

可选安装的 OpenWrt 插件，给 HomeNet App 提供进阶功能。不装也能用 App 的基础功能；装了以后 App 会自动检测到。

- 要求：OpenWrt 23.05 以上（在 25.12.6 上测试），装了 LuCI（自带 rpcd-mod-ucode、ucode-mod-fs / uci、nftables）
- 可选：`curl`（经路由器核对出口、我的规则热加载、场景里切代理分组）、`ethtool`（关闭 EEE）、nikki（直连 / 全部代理 / 我的规则）
- 不写死任何 IP、分组名、节点名：LAN 网段读 `network.lan`，WAN 读 `network.wan`，代理内核的端口和密钥读 nikki（或 OpenClash）自己的配置

## 功能

| 功能 | 怎么做 |
|---|---|
| 中文备注 | 存在 `/etc/config/homectl` 的 client 段 |
| 每台设备的速率、今日流量 | 自己的 nft 表 `inet homectl` 里按地址计数（动态集合） |
| 限速、暂停上网 | 同一张表：上行按 MAC、下行按 IP 限速；暂停按 MAC 丢包，发给路由器自己的包照常放行 |
| 暂停本机 | 路由器 5 分钟后自己恢复（后台计时进程） |
| 分流：全部直连 | 给这台设备的包打上 nikki 认的“绕过 DSCP”（`nikki.proxy.bypass_dscp`），不用重启 nikki |
| 分流：全部代理、我的规则 | 写成 nikki 的 `rule_provider` / `rule` 段（名字都以 `homectl_` 开头，排在你自己的规则前面），规则集文件在 `/etc/nikki/run/homectl/`。**第一次启用、或用了新的目标分组时要重启一次 nikki**（App 里会长按确认）；之后改规则只让代理内核重读规则集，不重启 |
| 流量日历、套餐、每日限额 | 每分钟读 WAN 网卡计数，按天记在 `/etc/homectl/usage.json`（每小时落盘一次） |
| 网速 24 小时曲线 | 每分钟一个点，存在内存（`/tmp/homectl`），重启清空 |
| WAN 断线记录 | hotplug 脚本记下每次 WAN 断开 |
| 告警 | 每分钟判定：月流量 / 日流量到门限、WAN 一小时断开太多次、重点线路出口不对；可以填一个推送地址（ntfy、Bark 之类，POST JSON） |
| 定时任务 | 写进 root 的 crontab，每行带 `#homectl` 标记；只能做白名单里的事：重启路由器、备份、更新订阅、开关 Wi-Fi、切场景 |
| 订阅管理（nikki） | 查看、更新、切换、换地址、添加、删除。先下载、用内核校验，再重启 nikki 并测兜底分组；节点不通就写回旧配置。内容没变不重启。App 和日志里只显示脱敏后的地址 |
| 场景 | 一组步骤：代理模式、分组切到哪个节点、开关 Wi-Fi、暂停设备 |
| 配置备份 | `sysupgrade -b`，存在 `/etc/homectl/backups`（最多 8 份），可以下载到手机；恢复前自动再备份一份，恢复后重启 |
| WAN 看门狗、EEE、指示灯、SSH 只允许内网 | WAN 看门狗：网关连续 3 分钟 ping 不通或 4 分钟拿不到 IP 就重置 WAN（已有别的看门狗时不开）；其余照字面 |
| 在外面核对出口 | 经代理内核的 mixed 端口请求核对地址 |

## 安装

在电脑上（把 `192.168.1.1` 换成你的路由器地址）：

```sh
npm run router-plugin            # 在本仓库里打包，产物 router-plugin/dist/homectl-0.2.0.tar.gz
scp router-plugin/dist/homectl-0.2.0.tar.gz root@192.168.1.1:/tmp/
ssh root@192.168.1.1
```

在路由器上：

```sh
cd /tmp && tar xzf homectl-0.2.0.tar.gz && sh homectl-0.2.0/install.sh
```

`install.sh` 做的事（全部列在这里）：

1. 检查依赖（rpcd-mod-ucode、ucode-mod-fs / uci、nft、crontab），缺了就退出，什么都不改
2. 把当前 crontab 存一份到 `/etc/homectl/crontab.before-install`
3. 复制文件：`/usr/share/rpcd/ucode/homectl.uc`、`/usr/share/rpcd/acl.d/homectl.json`、`/usr/share/ucode/homectl/*.uc`、`/usr/libexec/homectl/*`、`/etc/init.d/homectl`、`/etc/hotplug.d/iface/95-homectl`、`/etc/config/homectl`（已存在就保留）；清单记在 `/etc/homectl/files.list`
4. `/etc/init.d/homectl enable && start`：建 nft 表 `inet homectl`（空规则，只计数），在 crontab 里加一行 `* * * * * /usr/libexec/homectl/tick #homectl`
5. `/etc/init.d/rpcd reload`（rpcd 带着会话重新启动，LuCI 不会掉线）

安装本身**不改** nikki、防火墙、Wi-Fi、网络的任何配置，也不重启它们。在 App 里用到的功能才会改对应的设置（每一项上面的表里都写了）。

## 远程访问（可选，需要一台有域名和 https 的服务器）

路由器用 SSH 主动连到你的服务器，把 rpcd、代理接口、F50 后台反向映射到服务器的 `127.0.0.1`；App 在外面经 https 访问，每个请求带一把密钥。家里不用开端口，手机不用开 VPN。

1. 路由器上生成密钥：`mkdir -p /etc/homectl-gateway/.ssh; dropbearkey -t ed25519 -f /etc/homectl-gateway/key`，记下公钥。
2. 服务器上建专用账号 `homenet`（shell 用 nologin），`authorized_keys` 写一行：
   `restrict,port-forwarding,permitlisten="127.0.0.1:18180",permitlisten="127.0.0.1:18181",permitlisten="127.0.0.1:18182" ssh-ed25519 …`
3. 服务器上放 [server/70-homenet.conf](server/70-homenet.conf) 和 [server/homenet.caddy](server/homenet.caddy)（密钥用 `openssl rand -hex 32` 生成）。
4. 服务器的主机公钥写进路由器的 `/etc/homectl-gateway/.ssh/known_hosts`（格式 `<IP> ssh-ed25519 …`），对不上会拒绝连接。
5. 路由器上配置后启动：

```sh
uci set homectl.gateway=gateway; uci set homectl.gateway.enabled=1
uci set homectl.gateway.url=https://你的域名/hn; uci set homectl.gateway.key=<密钥>
uci set homectl.gateway.ssh_host=<服务器 IP>; uci set homectl.gateway.ssh_user=homenet
uci set homectl.gateway.ufi=192.168.0.1:2333   # 没有 F50 就不设
uci commit homectl; /etc/init.d/homectl-gateway restart
```

6. 手机连着家里时，在 App「更多 → 远程访问」点“启用”。

通道以 nobody 运行：nikki 默认让 nobody 绕过代理，所以重启、停止 nikki 时通道不断。换密钥要同时改服务器和路由器，再在 App 里关闭、重新启用一次。

## 卸载 / 回退

```sh
sh /usr/libexec/homectl/uninstall.sh            # 保留设置和数据
sh /usr/libexec/homectl/uninstall.sh --purge    # 连 /etc/config/homectl 和 /etc/homectl 一起删
```

卸载会：停掉并删除 nft 表 `inet homectl`（限速、暂停立刻解除）、删掉 crontab 里所有带 `#homectl` 的行（你自己的行不动）、去掉 nikki 配置里 `homectl_` 开头的规则集段（不主动重启 nikki，下次重启生效；要立刻生效就 `/etc/init.d/nikki restart`）、删除安装的文件、`rpcd reload`。

如果 `uninstall.sh` 也坏了，手动回退：

```sh
/etc/init.d/homectl stop; /etc/init.d/homectl disable
nft delete table inet homectl
crontab -l | grep -v '#homectl' | crontab -
for s in $(uci -q show nikki | sed -n 's/^nikki\.\(homectl_[A-Za-z0-9_]*\)=.*/\1/p'); do uci delete nikki.$s; done; uci commit nikki
xargs rm -f < /etc/homectl/files.list
/etc/init.d/rpcd reload
```

用过“SSH 只允许内网”：`uci delete dropbear.@dropbear[0].Interface; uci commit dropbear; /etc/init.d/dropbear restart`。
关过指示灯：重启路由器即可恢复（或在 App 里打开）。

## 测试（本机，不碰路由器）

要先启动 Docker Desktop，用 OpenWrt 官方的 `openwrt/rootfs:x86-64-25.12.6` 镜像：

```sh
npm run test:router          # ucode 单测 + 集成测试（按上面的步骤安装、经 ubus 调每个方法、查 nft/uci/cron、卸载）
npm run test:router unit     # 只跑单测
npm run test:router e2e      # 容器里起 uhttpd + rpcd + 插件，用 App 的真实连接器从本机去连
```

容器里没有真实局域网、curl 和代理内核：arp 表用假文件（`HOMECTL_ARP`），curl 是假的（记下调用、回固定结果），nikki 只是一个记录调用的空脚本。所以“直连 DSCP 在真实流量上是否生效”“限速对经代理的 TCP 是否生效”“nikki 重启后规则集是否被加载”要在真路由器上确认。
