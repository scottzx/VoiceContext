# Yima 远端模块规格：基于 ds-harness-remote 协议

> 日期：2026-11-16
> 目的：定义 Yima 里那个独立模块的边界、协议与实现路径。
> 依据：`liguobao/ds-harness-remote`（MIT，2 965★）源码与 2026-11-16 对本机 desktop profile 的实测。
> 现状：Yima 已有一套 DSH remote chat（`dsh-remote-chat.md`），只吃了 DSH 原生 `session/*` 的十来个方法。本规格是它的替代路线，不是补丁。

---

## 1. 结论

**不自研协议，复用 `ds-harness-remote`。** 实测确认：

- 托管中转 `https://dsh.r2049.cn` 可用，Relay 路径连接耗时 **909ms**。
- Relay 传输是**纯 WebSocket**，不依赖 WebRTC。`forceRelay: true` 时 `AdaptiveTransport` 完全不碰 WebRTC/werift。
- 端到端加密是 Noise IK（X25519 + ChaCha20-Poly1305），中转在结构上解不开内容。
- 远端可用的能力面是 **105 个白名单端点**，覆盖会话、插件、Skills、工作区、模型、agent 预设、权限、设置、定时任务、终端、文件。

iOS 端需要的密码学原语 CryptoKit 全有：X25519（`Curve25519.KeyAgreement`）、ChaCha20-Poly1305（`ChaChaPoly`）、HKDF-SHA256、SHA-256。**没有第三方依赖。**

## 2. 三阶段

| 阶段 | 内容 | 依赖 |
|---|---|---|
| 一 | Yima 本地模块：能连、能列会话、能读目录。本机为主。 | 托管中转 `dsh.r2049.cn` |
| 二 | 通过该模块向 DSH 发指令、建会话、选模型、审批。 | 一 |
| 三 | 自建中转（`106.54.218.58`）。 | 二 |

阶段一、二都不需要自建中转。协议与服务端无关，换中转不改客户端。

## 3. 与现有 `dsh-remote-chat` 的关系

现有实现走 DSH 原生远端 API（`/api/session/*` + `/api/remote.mux`），自建 Swift 客户端 1 500 行。实测它的短板：

| 现象 | 原因 |
|---|---|
| WS 断、加载慢 | 重连 6 次后放弃；每轮重连都重新换一次 cookie；打开会话要串行 4 个来回；列表每 8 秒轮询 |
| 不能新建会话 | `session/create` 不传 cwd 和 agentPreset；创建是发第一条消息时才懒创建 |
| 不支持插件 | 宿主没在 `session/*` 命名空间暴露插件清单 |
| 不能改模型 | 取清单失败被静默置空，选择器与「宿主没模型」无法区分 |

新模块走 OSS 协议，这四条都有对应能力（见第 5 节）。**不打算把两套并存**：新模块是独立来源（Yima 侧「本机 / DSH / 远端」三者并列），旧的 remote chat 保留或摘除，由用户定。

## 4. 协议规格

### 4.1 传输

```
wss://<server>/ws/v1/connect
```

- `hello` → `hello.ack`：设备认证
- `secure.handshake` step 1/2：Noise IK 握手（客户端为 initiator）
- `connect.accepted`：中转分配数据通道
- 数据面：`harness.remote.call` / `harness.remote.stream.open` / `harness.remote.stream.close`

客户端首帧携带 `deviceId`、`accessToken`、`targetDeviceId`、能力集。

### 4.2 加密

- 算法：`Noise_IK_25519_ChaChaPoly_SHA256`
- prologue：`createNoisePrologue(connectionId, hostDeviceId, clientDeviceId)`
- 握手消息：客户端写 step 1，读 step 2，随后进入传输态
- 库：TS 用 `@lukeburns/clatterjs` + `@noble/*`；Swift 用 CryptoKit 自实现
- **golden vectors 在 `packages/protocol`**，Swift 侧必须对拍

### 4.3 RPC

```jsonc
// 能力发现
{"method": "harness.transport.describe", "params": {}}
// → { capabilities: ["harness.remote.v3", "plugin.route.v1", ...], workspaceTypes: [...] }

// 一元调用
{"method": "harness.remote.call",
 "params": {"endpoint": "session/list", "payload": {"args": {"_request": {}}}}}
// → { ok: true, value: ... }  或  { ok: false, error: { code, message } }

// 流式调用（job/list、workspace/follow 等）
{"method": "harness.remote.stream.open",
 "params": {"streamId": "...", "endpoint": "job/list", "payload": {"args": {...}}}}
```

### 4.4 服务端 API（建连前）

| 端点 | 用途 |
|---|---|
| `POST /api/v1/auth/refresh` | 用 refresh token 换 access token |
| `GET /api/v1/devices` | 列出本账号下的设备，找 role=host 的目标 |
| `GET /api/v1/devices/{id}` | 取目标的 `identityKey`、`membershipId` |

## 5. 实测能力清单（2026-11-16，本机 desktop profile）

连接 909ms，模式 Relay。

| 能力 | 端点 | 实测结果 |
|---|---|---|
| 会话列表 | `session/list` | 694 项，632 KiB，707ms |
| 新建会话 | `session/create` | 192ms，带 cwd；新会话立刻出现在列表 |
| 搜会话 | `session/search` | **本机部署禁用**（索引 `openAt: never`） |
| 模型目录 | `session/modelCatalog` | 14 provider / 103 模型 |
| 选模型 | `session/selectModel` | 返回确认 |
| agent 预设 | `agentPresets/list` | 11 个，含 standard（默认）与 7 个 `oneagents-acp-*` |
| 插件列表 | `pluginManager/listPlugins` | **236 个已安装插件**，带 enabled / fiberPhase / readOnlyReason |
| 插件开关 | `pluginManager/setPluginEnabled` | 在白名单内 |
| 插件市场 | `pluginManager/listBundles` | 可安装 bundle 列表 |
| 插件清单 | `pluginInventory/list` | 同 listPlugins |
| Skills | `skills/list` | 真实技能目录（1session 等） |
| 设置 | `settings/describe` | `writable: true` |
| 权限预设 | `permissionPresets/catalog` | read-only / workspace-write / danger-full-access / auto |
| LLM provider | `llm/listProviders` | 14 个 |
| 斜杠命令 | `commands/list` | `/compact`、`/export` 等 |
| 定时任务 | `schedule/catalog` | 真实条目 |
| 终端 | `harness.terminal.v1` | 能力存在 |
| 工作区 | `workspace/*` | 流式，走 stream carrier |

白名单共 105 个端点，见 `packages/plugin/src/harness-remote-bridge.ts` 的 `HARNESS_REMOTE_ALLOWLIST`。

**未覆盖**：`session/delete` 不在白名单，删会话要在 Host 本地做。

## 6. iOS 实现要点

### 6.1 传输

只用 Relay（纯 WebSocket）。iOS 不引入 WebRTC SDK，因此 LAN / P2P / TURN 在 iOS 侧不可用——4G 场景本来就该走 Relay。

```swift
let transport = RelayTransport(url: wssURL)  // 自己按 packages/webrtc/src/index.ts 实现
let client = RemoteClientCore(secureTransport, timeoutMs: 60_000)
```

### 6.2 必须复刻的坑

1. **每条 WS 只拥有一个 Peer。** Peer 随 socket 关闭而销毁，cookie 不能跨连接复用。握手时必须用新凭据。
2. **`Origin` 头要跟 base URL 一致**，否则被 CORS 挡。
3. **不要假设 `session/list` 分页。** 694 项 632 KiB 是实测值，移动端要限流渲染或先做本地过滤。
4. **流式端点不能走一元调用。** `job/list`、`workspace/follow` 必须用 `harness.remote.stream.open`，用错会得到 `stream Remote methods must be opened through the stream carrier`。
5. **参数形状要照 `packages/client-core/src/harness-alpha-client.ts`。** 猜形状会得到 `arguments-invalid`，错误信息不指出正确形状。
6. **`session/create` 要显式传 cwd**，否则落在宿主默认目录。

### 6.3 加密移植

CryptoKit 自实现 Noise IK，步骤：

1. `Curve25519.KeyAgreement` 算共享密钥，HKDF-SHA256 派生（salt `dsh-remote-v1`，info `remote-channel`）。
2. ChaCha20-Poly1305 密封记录，nonce 单调递增。
3. 与 `packages/protocol` 的 golden vectors 对拍。

`packages/crypto/src/noise.ts` 只有 173 行，`packages/crypto/src/index.ts` 提供了 `deriveSharedKey`，可作参照。

## 7. 已知限制

- **托管中转不是我们的。** `dsh.r2049.cn` 由他人运营。它看到连接元数据（谁、什么时候、流量大小），但看不到内容——端到端密封在客户端和 Host 之间完成。它仍是第三方资产，阶段三自建才是长期解。
- **移动网络握手超时。** OSS 的 `.env.example` 里 `DSH_SERVER_HELLO_TIMEOUT_MS=5000` 默认 5 秒，注释明确说移动网络要调大。本机实测 16:41 那次断连就是 `CONNECTION_FAILED` 后连续 8 次 `CONNECTION_NOT_FOUND`。自建时必须调。
- **Codex / Cursor / Antigravity / Pi / OpenCode 是空的。** 本机只装了 Cursor 和 Claude 的二进制，其余报 `*_BINARY_UNAVAILABLE`。这些是 OSS 想额外接的 ACP 后端，与 DSH 本身的遥控无关。
- **会话列表体积。** 694 项已经 632 KiB。生产环境要靠 `session/search` 或游标，但本机部署把 search 关了。

## 8. 待办

- [ ] Swift 侧 Noise IK 实现 + golden vectors 对拍
- [ ] Swift 侧 Relay 传输 + 帧编解码
- [ ] Yima 内模块边界：与「本机」会话来源如何并列
- [ ] 阶段一验收：列出 DSH 会话、打开一个会话、读到内容
