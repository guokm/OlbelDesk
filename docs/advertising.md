# 广告运营模块（olbel Desk）

客户端里有三个推广位，内容来自你自己服务器上的一个 JSON 文件。改推广内容只要改这个 JSON，不用重新打包客户端。

| 位置 | `placement` | 显示条件 |
| --- | --- | --- |
| 左侧导航下方 | `sidebar` | 导航和状态栏之间的空位不少于 156 像素时是卡片，不少于 246 像素才带图片；52–155 像素时只显示一行标题 |
| 首页最下方横幅 | `home_banner` | 首页内容区高度不少于 640 像素；单独占一行，不遮挡内容 |
| 关于页 | `about` | 有内容就显示 |

没有内容、被关闭或窗口太小时，推广位完全不占空间。远程控制画面、文件传输窗口和弹窗里没有推广位。

## 一、打包时开启

默认关闭。要启用，总开关和域名白名单必填，另外 JSON 地址和内置推广（见下）至少有一个。没填 JSON 地址就不会发出任何请求：

| 参数 | 含义 | 例子 |
| --- | --- | --- |
| `OLBEL_ADS_ENABLED` | 总开关，填 `true` | `true` |
| `OLBEL_ADS_CONFIG_URL` | JSON 的地址，必须是 `https://` | `https://ads.example.com/desktop-ads.json` |
| `OLBEL_ADS_ALLOWED_HOSTS` | 允许的域名，逗号分隔 | `ads.example.com,www.example.com,*.shop.example` |

写进源码根目录的 `brand.local.env`（不会提交），`res/brand/build_mac.sh` 打包时会自动带上：

```
OLBEL_ADS_ENABLED=true
OLBEL_ADS_CONFIG_URL=https://ads.example.com/desktop-ads.json
OLBEL_ADS_ALLOWED_HOSTS=ads.example.com,www.example.com
```

直接用 Flutter 编译时：

```bash
flutter build macos --release --dart-define=OLBEL_ADS_ENABLED=true --dart-define=OLBEL_ADS_CONFIG_URL=https://ads.example.com/desktop-ads.json --dart-define=OLBEL_ADS_ALLOWED_HOSTS=ads.example.com,www.example.com
```

**域名白名单打进客户端，之后不能远程修改。** 配置文件、图片、跳转链接的域名都要在里面。如果用联盟短链接，填的是短链接自己的域名；浏览器打开之后再跳到哪里，客户端管不到，请确认短链接可信。`*.shop.example` 只匹配子域名，不包含 `shop.example` 本身。

### 内置推广

源码根目录放一个 `brand.local.ads.json`（不会提交），格式和线上 JSON 一样，打包时会装进客户端。

- 线上 JSON 不存在（404）、写错或连不上又没有缓存时，显示内置推广；线上有合法内容时以线上为准。
- 线上 JSON 写 `"enabled": false`，内置推广也一起隐藏。
- 内置推广只显示文字，`image` 不起作用。改它要重新打包，平时请改线上 JSON。

## 二、修改推广链接

1. 复制 [`config/desktop-ads.example.json`](../config/desktop-ads.example.json)，按下表改内容。换推广链接就是改 `url`。
2. 上传到 `OLBEL_ADS_CONFIG_URL` 指向的地址。
3. 已打开的客户端在下一次刷新时更新（默认一小时），重启客户端会马上读取。

| 字段 | 必填 | 说明 |
| --- | --- | --- |
| `version` | 是 | 固定为 `1` |
| `enabled` | 是 | `true` 才显示。改成 `false` 是全部下线的总开关 |
| `refresh_minutes` | 否 | 刷新间隔，默认 60，范围 15–1440 |
| `ads[].id` | 是 | 字母、数字、`-`、`_`，最多 64 个字符，不能重复。用户关闭按这个 id 记录，换新活动时请换 id |
| `ads[].placement` | 是 | `sidebar`、`home_banner` 或 `about` |
| `ads[].title` | 是 | 最多 40 个字 |
| `ads[].url` | 是 | 点击后用系统默认浏览器打开的 `https` 链接 |
| `ads[].description` | 否 | 最多 120 个字 |
| `ads[].button` | 否 | 按钮文字，最多 12 个字。侧栏没有按钮，整张卡片可点。小窗口里侧栏只有一行，标题约 8 个汉字以内才能完整显示 |
| `ads[].image` | 否 | `https` 图片，PNG、JPEG 或 WebP，最大 1 MB。侧栏建议 2:1，横幅建议 84×44 的倍数 |
| `ads[].enabled` | 否 | 默认 `true`，填 `false` 单独下线这一条 |
| `ads[].priority` | 否 | 整数，默认 0。同一位置只显示一条，数字大的优先 |
| `ads[].start` / `end` | 否 | 开始、结束时间，必须带时区，例如 `2026-01-01T00:00:00+08:00` |
| `ads[].platforms` | 否 | `macos`、`windows`、`linux` 的列表，不填表示全部 |
| `ads[].min_version` / `max_version` | 否 | 客户端内核版本范围，含两端，例如 `1.5.5` |

某一条写错只会跳过这一条，原因写在客户端日志里（搜 `Promotions`）。整个文件不是合法 JSON 时，所有推广都会隐藏。文件最大 64 KB，最多 50 条。

## 三、用户能做什么

- 每条推广都标注「推广」。点右上角的叉，这一条当天不再显示，第二天恢复。
- 设置 → 常规 里有「显示推广内容」开关，关闭后立即隐藏，也不再发请求。只有开启了推广的安装包才有这个开关。

## 四、网络和缓存

- 加载在后台进行，不影响启动、连接和远程控制。每个请求最多 5 秒。
- 服务器暂时连不上（断网、超时、5xx）时继续用缓存，最多 24 小时，之后清除。
- 配置改为 `enabled: false`、内容为空、返回 404/410 或格式错误时，立即隐藏并清除缓存。带内置推广的安装包在返回 404/410 或格式错误时会改为显示内置推广。
- 图片下载失败或无法解码时只显示文字。

## 五、安全和隐私

- 只允许 `https` 和 443 端口，配置、图片、跳转链接都要在白名单里。`javascript:`、`file:`、自定义协议、IP 地址、带账号的地址一律拒绝。
- 重定向由客户端逐次检查，最多 2 次，跳到白名单以外就放弃。
- 不内嵌网页，不执行远程代码，图片不支持 SVG，不会自动打开浏览器。
- 请求里没有设备 ID、连接记录或任何标识，也没有接入统计或追踪 SDK。你的服务器仍然会看到访问者的 IP 地址，这是任何网络请求都有的。需要统计点击时，请在推广链接里加渠道参数，在自己的网站上统计。

## 六、代码位置和测试

- `flutter/lib/models/ad_model.dart`：格式和域名校验
- `flutter/lib/services/ad_service.dart`：下载、缓存、刷新、关闭记录
- `flutter/lib/desktop/widgets/ad_sidebar.dart`、`ad_banner.dart`、`ad_common.dart`：界面

```bash
cd flutter && flutter test test/olbel_ads_test.dart
```
