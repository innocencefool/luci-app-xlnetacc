# luci-app-xlnetacc（v2.0.1）

OpenWrt / LuCI 的迅雷快鸟（XLNetAcc）宽带提速客户端，2.0 重构版。

- **新协议栈**：直接对接 2026 年仍在使用的 `speedup.xunlei.com` Web API 与 `xluser` 登录链路（设备风控、验证码令牌、PKCE OAuth、1 小时提速租约），不再使用已退场的旧协议 300/旧版 shell 客户端。
- **现代 OpenWrt**：面向 **OpenWrt 25.12.6（apk）** 与 LuCI JavaScript 客户端视图；后台用 **ucode** 实现，不再依赖 Lua CBI、wget 或 openssl-util。
- **自动续期**：守护进程按间隔检查 `v2/check_status`，租约到期或被关闭后自动重新 `open`；不需要也不存在 keepalive 接口。
- **纯下载提速**：新 API 没有上行加速控制，也不提供网页端的“提速带宽”等控制；旧的 `down_acc` / `up_acc` / `relogin` 配置已不再使用。

> 上游项目：[sensec/luci-app-xlnetacc](https://github.com/sensec/luci-app-xlnetacc)。本版本经过 2026-12 的实际账号 API 验证与本地 mock 回归测试；迅雷接口并非公开稳定 API，未来如再变更可能需要适配。

### v2.0.1（2026-12-26）

- 修复守护进程 `get_wan_ip()` 每个周期新建 ubus 连接但未释放的问题。该泄漏在连续运行数天后会耗尽 ubusd 的连接/文件描述符上限，导致 LuCI 登录页出现 `left-hand side expression is null` 或 `Failed to connect to ubus` 错误；同时守护进程也会因拿不到 WAN IP 而停在 `waiting_network`。
- 现在每次读取 WAN 状态后（包括错误路径）都会显式调用 `disconnect()`，并在 `tests/integration.sh` 增加连接配平回归断言（`open` 次数必须等于 `close` 次数）。
- 已在真实 AX3000T 上复现、热修复并验证：修复后守护进程 FD 稳定在 8 个，ubusd 回到 27 个，LuCI 登录页恢复，提速重新进入 `active`（100 → 500 Mbps）。

## 功能

- 账号密码登录，自动完成 xluser 设备指纹与验证码令牌初始化。
- PKCE（S256）OAuth 授权换取提速专用 token；自动刷新 xluser token、轮换 refresh token。
- 下载提速 100 → 500 Mbps（以账号实际会员/宽带权益为准），状态中显示基础带宽与目标带宽。
- 下载/上行、会员到期时间、绑定宽带与当前宽带校验。
- 守护进程 1 小时租约到期后自动重新开启；网络抖动、token 失效自动恢复。
- 网页状态面板（5 秒刷新）、登录并启用、注销并停止、服务日志查看。
- 退出时优雅关闭：先请求关闭远端提速，再写停止状态，避免残留提速租约。
- 配置、会话文件权限均为 `0600`；日志不记录密码或 token；rpcd 状态接口不返回 token。

## 环境与依赖

- **测试目标**：OpenWrt 25.12.6 x86_64（apk）；需要 LuCI 2（`luci-base` 及主题/管理页面）才能显示网页。
- 运行时依赖（包会自动拉取）：`luci-base`、`curl`（含 `ca-bundle`）、`ucode-mod-fs`、`ucode-mod-digest`、`rpcd-mod-ucode`；`ucode` 由 `luci-base` 带入。
- 仅支持 **新 speedup Web API**。旧版 `luci-app-xlnetacc 1.x` 的 Lua/CBI 与 `/usr/bin/xlnetacc.sh` 旧 shell 实现已被替换；旧脚本调用方式通过兼容包装器保留一部分。

## 安装

### 使用仓库提供的 APK

`dist/luci-app-xlnetacc-2.0.1-r1.apk` 是用 OpenWrt SDK 25.12.6 构建的本地未签名包，`PKGARCH=all`；同目录 `SHA256SUMS` 为其校验值：

```sh
scp dist/luci-app-xlnetacc-2.0.1-r1.apk root@192.168.1.1:/tmp/
ssh root@192.168.1.1
apk add --allow-untrusted /tmp/luci-app-xlnetacc-2.0.1-r1.apk
```

如果路由器已配置官方/自定义软件源，也可以把 APK 放入软件源后执行 `apk update && apk add luci-app-xlnetacc`。

安装后：

1. 刷新或重新登录 LuCI（必要时重启 `rpcd` 或清 `/tmp/luci-*cache*`）。
2. 打开 **服务 → XLNetAcc**。
3. 填写迅雷账号、密码，点击 **登录并启用**（或先保存并应用，再点登录）。

命令行等价操作：

```sh
/etc/init.d/rpcd reload
# 清 LuCI 缓存（可选）
rm -rf /tmp/luci-indexcache.* /tmp/luci-modulecache
```

### 从源码构建（SDK 25.12.6）

仓库根目录的 `Makefile` 是标准 OpenWrt package Makefile，不依赖 `luci.mk`；`tools/po2lmo` 仅用于开发时重新生成翻译 lmo，构建时不需要。

```sh
# 以 OpenWrt SDK 25.12.6 x86_64 为例
cd openwrt-sdk-25.12.6
./scripts/feeds update -a
./scripts/feeds install -a
git clone https://github.com/sensec/luci-app-xlnetacc.git package/luci-app-xlnetacc
echo 'CONFIG_PACKAGE_luci-app-xlnetacc=m' >> .config
make defconfig
make package/luci-app-xlnetacc/compile V=s -j$(nproc)
# 产物: bin/packages/x86_64/base/luci-app-xlnetacc-2.0.1-r1.apk
```

在完整固件源码中放到 `package/luci-app-xlnetacc`，`make menuconfig` 选择 **LuCI → Applications → luci-app-xlnetacc**，再执行 `make` 即可。也可以把本仓库加入自定义 feed。

GitHub Actions 工作流 `.github/workflows/build.yml` 会在每次推送/PR 时用 25.12.6 SDK 构建 APK 并上传为 artifact。

## 配置

UCI 配置文件：`/etc/config/xlnetacc`，节名 `general`（`config general 'general'`）。

| 选项 | 默认 | 说明 |
| --- | --- | --- |
| `enabled` | `0` | 是否启用后台服务；网页登录/保存应用时自动维护。 |
| `account` | 空 | 迅雷账号（邮箱、手机号或账号名）。 **必填**。 |
| `password` | 空 | 迅雷密码。 **以明文保存在 UCI 中**，见“安全”。 **必填**。 |
| `network` | `wan` | WAN 逻辑接口名（LuCI 网络接口选择框），用于读取 IPv4 与绑定出口。 |
| `keepalive` | `5` | 状态检查间隔（分钟，1–60）。也是租约检查周期。 |
| `timeout` | `20` | 单次 HTTP 请求超时（秒，5–120）。 |
| `logging` | `1` | 是否写入 `/var/log/xlnetacc.log`。 |
| `verbose` | `0` | 是否输出详细调试日志（依赖 `logging=1`）。 |

旧版配置中的 `down_acc`、`up_acc`、`relogin` 会被忽略；新客户端始终只做下载提速，不再有独立的上行开关。

运行文件：

| 路径 | 权限 | 说明 |
| --- | --- | --- |
| `/var/run/xlnetacc/status.json` | 运行态 | 当前状态（不含 token） |
| `/var/run/xlnetacc/daemon.pid` | 运行态 | 守护进程 PID |
| `/etc/xlnetacc/session.json` | `0600` | 账号摘要、设备 ID、xluser/speedup token；**敏感，勿备份/分享** |
| `/var/log/xlnetacc.log` | 日志 | 运行日志，默认不写密码/token |

## 使用说明

- **登录并启用**：用表单当前填写的账号/密码通过 rpcd 提交，先保存凭据并测试登录；成功后自动写 `enabled=1`、启用 init 并启动守护进程。成功后状态会变为“运行中 / 已提速”。
- **保存并应用**：保存所有配置项并重启/停止服务；如果 `enabled=0` 则停止服务，如果 `enabled=1` 则启动并立即尝试提速。退出服务时会请求关闭远端提速。
- **注销并停止**：停止守护进程并关闭远端提速、清除会话、写 `enabled=0` 并禁用开机启动。
- **状态面板**：显示服务/阶段、登录状态、会员信息、提速状态、基础→目标带宽、绑定宽带与当前宽带、最后更新、最近错误。每 5 秒刷新。
- **日志**：页面底部显示 `/var/log/xlnetacc.log` 最近 200 行。
- **交互验证**：若迅雷触发风控验证码，登录会返回验证码链接；页面显示“打开验证页面”链接。完成验证后重新登录（可能需要按提示保存后重试）。当前实现不会自动破解图形验证码。

## 架构

```
LuCI 视图  files/htdocs/.../view/xlnetacc/main.js
     │  rpc: luci.xlnetacc.{status,read_log,apply,login,logout}
     ▼
rpcd 插件  /usr/share/rpcd/ucode/xlnetacc.uc
     │  调用 /usr/bin/xlnetacc login|logout；作为任务启动/停止 init 服务
     ▼
procd init /etc/init.d/xlnetacc ──► /usr/bin/xlnetacc daemon
                                       = ucode /usr/share/ucode/xlnetacc/cli.uc daemon
                                          ├─ runner.uc  周期调度、状态机、关闭
                                          ├─ auth.uc    token 刷新/OAuth 授权/回退登录
                                          ├─ api.uc     xluser + speedup API
                                          ├─ http.uc    curl --config 传输（临时文件、清理）
                                          └─ store.uc   原子状态/会话/日志
```

### 新 API 调用链

登录（仅首次或需要重新密码登录时）：

1. `GET https://xluser-ssl.xunlei.com/risk?cmd=algorithm&t=<ms>`：解析 `xa="..."` 盐。
2. `POST /risk?cmd=report`：`{xl_fp_raw, xl_fp=md5(raw), version:2, xl_fp_sign=md5(salt+raw)}` → `deviceid`（`wdi10.<64hex>`）。短设备 ID 取后 32 位。
3. `POST /v1/shield/captcha/init`：带设备头，取得 `captcha_token`；若返回 `url` 则需要人工验证。
4. `POST /v1/auth/signin`：账号/密码 + `x-captcha-token` + `Cookie: deviceid=...` → xluser `access_token`、`refresh_token`（约 2 小时）。
5. `POST /v1/user/authorize`（Bearer xluser token） + `POST /v1/auth/token`（`authorization_code`）：PKCE S256 换得 speedup `access_token`（约 2 小时，**无 refresh_token**）；`user_id` 与账号匹配。

周期同步（默认每 5 分钟，另加异常退避）：

1. 通过 `ubus call network.interface.<network> status` 取 IPv4；HTTP 请求 `--interface <IPv4>` 绑定 WAN 出口。取不到地址时等待 30 秒重试。
2. `auth.ensure_speedup`：speedup token 仍有效（留 5 分钟余量）则复用；临近过期先尝试 xluser `refresh_token` 刷新，再 PKCE 重新授权；xluser 刷新失败则回退密码登录。
3. `GET /v1/user_query?user_id=...`：会员资格、到期时间、绑定宽带、当前宽带、`is_current_lan_equal_to_bound_lan`。
4. `GET /v2/check_status?user_id=...`：以 `data.is_speedup` 作为是否已提速的唯一判据，同时读取 `speed_data` 带宽。
5. 如未提速：会员有效且绑定宽带一致时 `POST /v1/open`，随后最多 10 次、每 3 秒轮询 `v2/check_status`；成功后进入 active，失败写错误并退避。
6. 如已提速：更新带宽/状态并等待下一个检查周期；1 小时租约到期后远端 `is_speedup` 变 `false`，下一周期自动再次 `open`。

安全语义（已在实现中显式处理）：

- `Authorization` 使用**原始** speedup access token（不带 `Bearer`），并带 `Platform: web`、`Version-name: ""`、`X-Device-Id`、`Channel: ""`；除 `/v1/ip` 外所有 speedup 调用都带 `user_id` 查询参数。
- 无效 token 时迅雷可能返回 `ret=0` 的访客数据（`coop:"xunlei_nologin"`，甚至 `is_vip:true`）。客户端要求 `ret==0`、`coop!="xunlei_nologin"` 且返回 `user_id` 匹配，否则按认证失败处理。
- speedup `ret=16` 视为认证失败并清除 speedup token；下一周期重新授权。
- 使用 `v2/check_status` 的 `is_speedup` 判断 active；`v1/user_query.is_speedup` 表示“符合条件”，不代表正在提速，不能用它判断。
- 停止/注销时优先用当前 token `POST /v1/close`；若 token 缺失/失效，会先尝试刷新/重新授权再 close。`close` 和重复 `open` 都是幂等的。

错误退避：网络/超时 15 秒；认证失败 120 秒；验证码 300 秒；API `ret=11/720` 300 秒；其他 60 秒。阶段会在调用前写入 `status.json`，因此页面能看到“登录中/发起提速中”等中间状态。

### 提到的接口（2026-12 实测）

- xluser：`/risk?cmd=algorithm|report`、`/v1/shield/captcha/init`、`/v1/auth/signin`、`/v1/auth/token`、`/v1/user/authorize`。
- speedup：`/v1/user_query`、`/v2/check_status`、`/v1/check_status`（仅调试查看租约；客户端已不使用）、`/v1/open`、`/v1/close`、`/v1/ip`。
- 不使用旧协议 300 的 `/v2/recover`、`/v2/upgrade` 或旧门户接口；混用会与新版提速冲突。

## 安全与隐私

- `account` 与 `password` 明文存放在 `/etc/config/xlnetacc`（安装权限 `0600`，UCI 读取需要 root）。这是 OpenWrt 上 Swiss Army Knife 类“替你登录第三方账号”的常见做法；请不要把该文件提交到版本库，且只安装可信来源的包。
- `/etc/xlnetacc/session.json` 包含长效刷新令牌与临时访问令牌，权限 `0600`；泄露等同于账号登录态，请保护备份、诊断包与 root 访问。
- 不要把迅雷账号/密码、`session.json`、浏览器 cookie 或带 token 的日志提交到 Git、issue、论坛或聊天记录。
- rpcd 的 `status`/`read_log` 不返回密码或 token；日志只记录接口阶段、状态与错误，不记录 Authorization 或请求体。
- 所有 HTTP 走 HTTPS（curl + `ca-bundle`）；证书校验失败时应先修系统时间/证书，而不是关闭验证。
- 迅雷接口属于第三方私有接口，账号使用风险与合规由使用者自行承担；本项目不包含绕过验证码或风控的代码。

## 从 1.x 升级 / 迁移

- 包名保持 `luci-app-xlnetacc`；`/etc/config/xlnetacc` 是 conffile，升级保留。已有的 `account`、`password`、`network`、`enabled` 可直接复用；`down_acc` / `up_acc` 等旧项被忽略。
- 新实现首次启动时会创建新设备指纹与会话；旧会话文件不存在，需重新登录一次。之后自动续期。
- 旧 Lua 控制器/CBI 视图（`files/luci/*`）已删除；新菜单由 `/usr/share/luci/menu.d/luci-app-xlnetacc.json` 提供，首次加载后如果菜单未出现，退出重登 LuCI 或清缓存。
- `/usr/bin/xlnetacc.sh` 作为兼容入口保留（映射旧参数到新 CLI）；旧 shell 守护进程在升级后的首次 init start/stop 时会按进程名 `xlnetacc.sh` 清理。
- 1.x 的旧协议（协议 300）已停止维护；本包**不支持**回退到旧客户端。若需旧版请自行使用历史 tag（但旧接口可能已不可用）。

## 测试与验证

```sh
# 宿主机 ucode（需带 fs / digest 模块）+ python3 + curl
UCODE=/opt/ucode-src/build-host/ucode bash tests/run.sh
```

- `tests/unit.uc`：49 项单元断言，覆盖工具函数、风险设备指纹、密码登录（含验证码/错误密码/本地化错误）、refresh token、PKCE 授权码交换、原始 Authorization/user_id 语义、访客兜底、`ret=16`、`open ret=11`、超时分类等。
- `tests/integration.sh`：启动本地 `tests/mock_xunlei.py`，通过真实 CLI 路径（curl）验证：登录全链路 → daemon 打开提速 → 状态 active → SIGTERM 优雅关闭 → token 过期后 refresh + 复用会话 → 注销清会话 → 错误密码失败。共 6 个阶段。
- CI：`.github/workflows/build.yml` 构建 APK。

### 本次重构的验证记录（2026-12）

- SDK 25.12.6 编译 APK 成功（产物见 `dist/`）；解包检查了 20 个文件及权限（init/hotplug/CLI 为 0755，`/etc/config/xlnetacc` 与会话文件为 0600）。
- 主机测试：`tests/unit.uc` 49 项通过；`tests/integration.sh` 6 个阶段全部通过（v2.0.1 起另含 ubus 连接 `open`/`close` 配平断言）。
- 实际 API 验证：新链路登录、PKCE 授权、提速打开（100 → 500 Mbps）、SIGTERM 优雅关闭、关闭后远端 `is_speedup=false`、token refresh 轮换均验证通过；验证结束账号保持关闭。
- OpenWrt 25.12.6 实机验证：用 ImageBuilder 构建含 `luci` + 本包的 x86_64 ext4 镜像并在 QEMU 启动；`ubus -v list luci.xlnetacc` 列出全部方法；经 `rpcd -> CLI -> procd -> daemon` 完成真实登录并进入 `active`；LuCI HTTP 登录、菜单接口（含本应用）、`/admin/services/xlnetacc` 路由和 Chrome/Playwright 浏览器渲染（状态、带宽、按钮、日志）均通过；`rpcd logout` 后会话删除、`enabled=0`、守护进程停止且远端 `is_speedup=false`。
- 真实硬件验证：在 AX3000T（OpenWrt 25.12.6，aarch64）上通过 SSH 安装本仓库 `dist/` APK；`rpcd login` 经 `wan`（PPPoE，`61.170.239.237`）登录成功，守护进程将提速从 100 Mbps 开启到 500 Mbps；`rpcd apply` 重启守护进程后恢复 `active`；LuCI 页面在已登录的 Chrome 中正常渲染（中文界面、状态、带宽、日志）；配置文件与会话文件权限均为 `0600`。实机验证后服务保持启用并处于提速状态。
- 真实运行中曾出现一次 TLS 连接重置（`curl: (35)`），守护进程按退避策略下一周期自动恢复并成功提速，验证了容错路径。

开发主机测试要求：`ucode` 主机二进制（可用 OpenWrt SDK 的 host 包或自行编译，开启 fs/digest）、`python3`、`curl`；`UCODE` 指向可执行文件。测试只连接本地 mock，不需要也不包含真实账号。

### 重新生成翻译

视图字符串在 `files/htdocs/luci-static/resources/view/xlnetacc/main.js` 使用 `_()` 包裹，中文翻译位于 `po/zh_Hans/xlnetacc.po`，编译后的 `lmo` 随包安装到 `/usr/lib/lua/luci/i18n/xlnetacc.zh-cn.lmo`：

```sh
gcc -O2 -o tools/po2lmo/src/po2lmo tools/po2lmo/src/po2lmo.c tools/po2lmo/src/template_lmo.c
tools/po2lmo/src/po2lmo po/zh_Hans/xlnetacc.po files/root/usr/lib/lua/luci/i18n/xlnetacc.zh-cn.lmo
```

修改字符串后请同步 PO 并重新生成 lmo。

## 排障

| 现象 | 检查 |
| --- | --- |
| 菜单没有 XLNetAcc | 确认包已装、`luci-base`/`rpcd-mod-ucode` 存在；`/etc/init.d/rpcd reload`；清 `/tmp/luci-indexcache.*`、`/tmp/luci-modulecache/`；退出 LuCI 重新登录。 |
| 页面显示已停止/无状态 | `service xlnetacc status`、`ps w | grep xlnetacc`、`logread -e xlnetacc`；确认 `enabled=1`、账号密码、`network` 是实际 WAN 逻辑接口。 |
| 登录失败“账号或密码错误” | 在迅雷官网确认账号密码；检查系统时间；看日志错误；若有验证码链接，先完成验证后重试。 |
| 提示绑定宽带不一致 | 套餐绑定的宽带与当前出口不一致；登录迅雷官网确认绑定宽带，或切换到对应 WAN。 |
| 提示没有会员/会员过期 | 账号需有有效的迅雷快鸟会员；页面显示会员到期时间。 |
| 显示提速中但不生效 | 等待最多约 30 秒轮询；查看 `status.json` 的 `last_error` 与日志；确认 WAN 出口/`network`；确认账号未在其他客户端冲突操作。 |
| 网络错误/HTTP 0 | 路由器 DNS、出口连通性、系统时间、`ca-bundle`；可 `curl -v https://speedup.xunlei.com` 排查。 |
| 升级后行为异常 | 确认旧 `xlnetacc.sh` 进程已退出；`/etc/init.d/xlnetacc restart`；删除 `/etc/xlnetacc/session.json` 后重登。 |

日志：

```sh
tail -n 50 /var/log/xlnetacc.log
logread -e xlnetacc
```

## 文件清单

- `files/ucode/xlnetacc/`：ucode 协议与守护进程核心。
- `files/root/usr/bin/xlnetacc`、`xlnetacc.sh`：CLI 入口与 1.x 兼容入口。
- `files/root/etc/init.d/xlnetacc`：procd 服务。
- `files/root/etc/hotplug.d/iface/95-xlnetacc`：WAN ifup/ifdown 触发启动/停止（运行中的守护进程每个周期都会重新读取 WAN IPv4）。
- `files/root/etc/config/xlnetacc`：默认配置。
- `files/root/usr/share/rpcd/ucode/xlnetacc.uc`、`files/root/usr/share/rpcd/acl.d/luci-app-xlnetacc.json`：rpcd 后端与 ACL。
- `files/root/usr/share/luci/menu.d/luci-app-xlnetacc.json`：LuCI 菜单。
- `files/htdocs/luci-static/resources/view/xlnetacc/main.js`：LuCI 视图。
- `files/root/usr/lib/lua/luci/i18n/xlnetacc.zh-cn.lmo`：编译后的中文翻译。
- `po/zh_Hans/xlnetacc.po`：翻译源文件。
- `tests/`：单元、集成、mock 与主机测试脚本。
- `dist/`：25.12.6 SDK 构建的未签名 APK（如存在）。

## 许可

GPL-2.0-only（沿用上游）。原始思路与 1.x 实现来自 [sensec/luci-app-xlnetacc](https://github.com/sensec/luci-app-xlnetacc) 及恩山论坛社区。
