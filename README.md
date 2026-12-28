# CN-Net-Control

（原名“代理监控”。应用标识和数据目录沿用 ProxyMonitor，升级后节点和日志不丢）

macOS 桌面客户端：每分钟测一次各 VLESS 节点的延迟，每 30 分钟测一次下载速度，写入本地 CSV。

- 自带 Xray 核心，每个节点一个独立进程，出站绑定物理网卡，不经过 v2rayN（含 TUN），v2rayN 开关与否都能测。
- 环境：Apple 芯片、macOS 14 以上、Xcode 命令行工具；本机需装有 v2rayN（编译时从中复制 Xray 核心，也可用环境变量 `XRAY` 指定路径）
- 编译：`./build.sh`，产物在 `build/`；打包 DMG：`./package.sh`，产物在 `dist/`；安装：先退出 App，再 `ditto "build/CN Net Control.app" ~/Applications/"CN Net Control.app"`
- 安装包不含任何节点，首次打开时列表为空。
- 首页的公网 IP 直连查询 ipv4/ipv6.ddnspod.com，失败时用 www.cloudflare.com；每 30 分钟，以及换网、唤醒、切到前台时刷新。
- 日志：`~/Library/Logs/ProxyMonitor/proxy-日期.csv`（不含节点密钥）
- 节点：`~/Library/Application Support/ProxyMonitor/nodes.json`（含密钥，仅本人可读，不要外发）
- 测试：`tests/run.sh`（用隔离目录和本机节点真实联网，不影响正在用的 App 和日志）

## 日志字段

| 字段 | 含义 |
|---|---|
| status | ok 正常；fail 断连（两个延迟目标都连不上，测速也没成功）；partial 部分失败但仍连通；local_down 本机断网、app_error 监控程序自身出错，都不算到节点头上 |
| local_ms | 本地网络对照：直连国内公共 DNS 的 TCP 握手耗时 |
| tcp_ms | 本机直连代理服务器的 TCP 握手耗时 |
| first_ms | 经代理新建连接并完成一次请求 |
| delay_ms | 经代理在已建连接上的一次请求（对比延迟用这个） |
| speed_mbps | 经代理从 Cloudflare 下载的平均速度，从收到首字节算起。空白且 error 里没有“测速：”表示这一轮没轮到测速 |

打开 App 时默认开启全部监控。监控期间会运行 `caffeinate -i -s` 防止休眠，全部停止或退出 App 时关闭；合盖仍可能休眠。

电脑睡眠期间没有记录，日志里表现为时间空档。

## 统计口径

- 时间段按自然日，最近 7 天含今天。
- 延迟次数、测速次数分开计，都不含本机断网和监控程序出错。平均值只算成功的测量。
- 断连：status 为 fail 且没有延迟和速度数据；连续失败算一次，两次失败间隔超过 5 分钟算两次。

## 与 v2rayN 的关系

只读 `~/Library/Application Support/v2rayN/guiConfigs` 里的线路和设置，从不写入。

- 一键导入：只导入 VLESS；除线路名外信息都相同的视为同一条，跳过。
- 首页和状态栏展示 v2rayN 当前使用的线路，它不在监控中时展示第一条。
- IPv6设置检测：本机网卡有公网 IPv6 地址时，v2rayN 的 Tun 模式设置必须开启「启用 IPv6」（否则真实 IPv6 会泄露），没有时必须关闭。
- 代理延迟：150 ms 以下绿，1000 ms 以下黄，其余和断连为红。线路良率：全通绿，全断红，其余黄。

## 图标

`icon/AppIcon.icns` 由 `swift icon/make.swift icon/avatar.png icon/AppIcon.icns` 生成；换头像时替换 `icon/avatar.png` 再运行一次。

## 开机自启

装进「应用程序」后首次运行默认开启，可在首页底部或系统设置的登录项里关闭。开机启动时恢复关机前的样子：当时开着哪个窗口就打开哪个，都没开就只留状态栏。

## IPv6 设置通知

检测变为不通过时弹一次系统通知，之后反复检测（包括重启 App）都不再弹，直到检测通过过一次。状态要稳定 10 秒并复查一致才算数。

## 折线图和悬浮窗

- 延迟图显示最近 240 轮（约 4 小时），下载速度图是同一时段里的测速（约 8 个点），宽度 4:1。
- 悬浮窗：半透明，浮在所有 App 和全屏窗口上方，拖动任意位置移动，会记住位置。
- 悬浮窗底色：有红灯为红色；没有红灯且至少两个黄灯为黄色；其余无色。
- 主窗口和悬浮窗只显示一个。启动程序、点状态栏或程序坞图标，都打开上次用的那个；右键状态栏图标有菜单。
