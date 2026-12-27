# hbbr WebSocket 中继第六轮优化与对比报告

> 注意：本文档仅记录本机回环实测结果及后续人工部署/回滚方案。本轮未修改任何线上服务器、防火墙或公网端口。

## 1. 修复的安全与限速缺陷

原 `relay_ws_pair::forward_dir` 使用无条件的 `if bytes.len() > 1024` 跳过限速逻辑：
- 任意发送大量 `<= 1024B` 二进制帧的连接均可完全绕过 `SINGLE_BANDWIDTH`、`TOTAL_BANDWIDTH` 与 `LIMIT_SPEED`（即使 IP 已被加入黑名单或已触发降级）。

### 第六轮修复方案（`src/relay_server.rs`）
引入非阻塞有界快通道令牌桶 `FastBucket`：
- **单连接快通道上限**：`min(SINGLE_BANDWIDTH / 8, 512 Kbit/s)`，突发 `64 KiB`。
- **全局共享快通道上限**：`max(TOTAL_BANDWIDTH / 10, 512 Kbit/s)`，突发 `256 KiB`。
- **黑名单/降级禁快通道**：`blacked || downgrade` 时全部帧一律进入 `blacklist_limiter` + `total_limiter`。
- **超额回落 + 债务记账**：`<= 1024B` 帧只有在单连接和全局快通道均扣减成功时才免等 bulk limiter，并计入 `fast_debt_bits`；一旦小包洪泛耗尽突发，立即回落到 `limiter` / `blacklist_limiter` + `total_limiter`。

## 2. 本机回环对比结果

测试环境：macOS Apple Silicon，本机回环 `ws://127.0.0.1:32219`，`SINGLE_BANDWIDTH = 128 Mb/s`，`TOTAL_BANDWIDTH = 1024 Mb/s`。

负载：256 × 64 KiB（16 MiB）连续视频流 + 200 × 32 B 并发交互输入探测包。

| 指标 | 原版串行 `relay()`（`docs/connection-modes.md` 既有记录） | 第六轮 `relay_ws_pair()`（含 `FastBucket` 防小包绕过） |
| --- | --- | --- |
| 输入单向延迟 P50 | 57–121 ms | **0.125 ms**（125 µs） |
| 输入单向延迟 P95 | 104–194 ms | **0.394 ms**（394 µs） |
| 输入单向延迟 Max | — | 3.354 ms |
| 视频吞吐量 | — | **16.28 MB/s**（16 MiB / 982.68 ms） |
| 小包洪泛限速 | 限速（但阻塞输入） | **已修复**（`fast_bucket_allows_burst_then_enforces_cap` 通过） |

> 说明：以上为本机回环单向中继转发延迟，不等同于真实公网 RTT 或鼠标到画面的端到端延迟。

## 3. 可复现测试命令

```bash
cd rustdesk/rustdesk-server
cargo +stable test
cargo +stable test --test ws_relay_bench -- --ignored --nocapture
```

## 4. 后续人工部署与回滚方案（未执行）

### 灰度部署
1. 备份当前线上 `hbbr` 镜像标签与配置文件。
2. 构建新镜像（不修改端口、密钥或 `hbbs`）。
3. 仅替换 `hbbr` 容器（升级瞬间既有中继会话会断开一次）。
4. 使用两台真实设备验证：远程桌面控制、文字滚动流畅度、大文件传输并发操作、断线重连。

### 一键回滚
将 `hbbr` 容器镜像切回备份的旧镜像标签并重启 `hbbr` 即可。
