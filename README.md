# AntigravityRemote

在 iPhone 上查看和操作电脑里的 Antigravity。**非官方 SwiftUI 原生客户端**，通过 Google Remote 后端连接 Windows 上已启用的官方 Remote Control；WebKit 仅用于登录。

当前版本 **0.4.8（14）**，最低支持 **iOS 16.0**。唯一第三方运行依赖为 **SwiftProtobuf 1.41.0**。本项目不隶属于 Google，也不是官方公开 SDK。

**仓库不包含 Google Remote 服务 API key。** 未提供本地配置时仍可编译和运行离线测试，但原生连接会明确提示缺少配置；实际连接需要已配置的本地构建及有效登录会话。

[构建状态与 IPA Artifact](https://github.com/Rongzihan-bio/AntigravityRemote/actions/workflows/build-ipa.yml) · [安全说明](SECURITY.md) · [贡献指南](CONTRIBUTING.md)

## 功能

- **电脑、项目与会话**：切换电脑和项目，搜索、新建会话，查看运行与待处理状态。
- **原生聊天**：文字、最多 4 张图片、实时回复、停止任务、模型选择，以及审批和问答卡片。
- **阅读体验**：Markdown 表格、代码复制、可缩放图片、产物与差异阅读，支持深浅色、Dynamic Type 和 VoiceOver。
- **PC 侧边聊天**：在主会话从屏幕右边缘向内滑入已有侧聊；点顶部标题可选择聊天，侧聊左上角返回主会话。不会新建副本或切换 PC 窗口。
- **切换缓存**：优先显示已读消息，再同步服务端；独立保留草稿和消息级阅读位置。首次打开默认读取最近 50 个步骤，可继续加载历史。
- **模型额度**：输入栏左下选择模型，右下显示对应 `5h / week` 剩余额度；Gemini 对应 Gemini 组，GPT / Claude 对应 Claude 组。缺失或无法确认的数据显示「—」，点按可查看明细。
- **Bark 跳转**：通过 `agremote://` 唤起或定位电脑与会话，兼容冷启动和未登录时的待处理跳转。

## 安装与连接

适用于**已经具备兼容 TrollStore 或越狱安装环境**的设备；本项目不提供 TrollStore 安装或系统修改工具。最低部署版本为 iOS 16，并不表示所有 iOS 16 设备都支持该安装方式。

1. 将按下文完成本地服务配置后构建的 `.tipa` / `.ipa` 导入已有的 TrollStore，或使用支持相应签名方式的越狱安装器。普通未越狱设备不能直接安装无证书包。
2. 在 Windows 上开启 Antigravity 官方 Remote Control，保持电脑和网络可用。
3. 打开 App 的设置，选择「登录 Google 账号」，由你本人完成网页登录。
4. 点击「我已登录，验证连接」；检测到凭据后按钮显示「完成并连接电脑」。原生电脑列表读取成功后即可选择会话。

登录页的「取消」只关闭页面，不验证连接。设置集中提供重新登录、同步、只读连接诊断和退出操作。覆盖安装同一 Bundle ID 的新版本通常会保留数据；卸载前请自行保存需要的草稿。

## Bark 示例

在设置复制唤起链接，或在聊天菜单复制包含电脑与会话标识的链接，填入 Bark 的 `url` 字段：

```text
agremote://open
agremote://reload
agremote://open?reload=1
agremote://open?instance=INSTANCE_ID&conversation=CONVERSATION_ID
agremote://open?conversation=CONVERSATION_ID
agremote://open?url=https%3A%2F%2Fantigravity.google.com%2Fr%2FINSTANCE_ID
agremote://open?path=%2Fr%2FINSTANCE_ID
```

省略 `instance` 时优先使用上次选择的电脑，归属不明时提示选择。普通唤起保留草稿，刷新只同步数据；写操作尚未确认时延后跳转。若通过 Bark HTTP 请求的查询参数传递整条链接，需要再做一层 URL 编码。

## 本地构建

需要 macOS、**Xcode 26 / Swift 6.2 工具链或更新版本**、XcodeGen、Python 3，以及运行测试所需的 iOS Simulator runtime。部署目标仍是 iOS 16.0；工具链版本与最低系统版本不同。

```bash
git clone https://github.com/Rongzihan-bio/AntigravityRemote.git
cd AntigravityRemote
brew install xcodegen
./build_ipa.sh
```

脚本通过 XcodeGen 生成工程，构建无证书真机 Release，并检查 Bundle ID、最低系统版本、URL Scheme 和 `Payload` 结构。输出：

```text
dist/AntigravityRemote-unsigned.ipa
```

需要 `.tipa` 扩展名时可复制同一安装包；扩展名不会改变内容或签名状态：

```bash
cp dist/AntigravityRemote-unsigned.ipa dist/AntigravityRemote-0.4.8.tipa
```

若本机存在 `ldid`，脚本会添加伪签名并校验本 App 的 Keychain entitlement；否则安装器需要使用 [`AntigravityRemote.entitlements`](AntigravityRemote/AntigravityRemote.entitlements) 签名。无需 Apple 开发者证书，但安装环境仍需支持这种包。

首次构建由 SwiftPM 获取固定版本的 SwiftProtobuf。普通构建使用仓库内已生成的协议类型，不下载 Google 前端或重新生成协议。

### 本地服务配置

[`Config/App.xcconfig`](Config/App.xcconfig) 可选加载未纳入版本控制的 `Config/Secrets.xcconfig`。需要原生连接时，先复制空值模板，在本地填写其中的 `AGREMOTE_API_KEY`（仅限你已获授权使用的服务配置），再重新构建：

```bash
cp Config/Secrets.example.xcconfig Config/Secrets.xcconfig
# 在本地编辑 Config/Secrets.xcconfig，然后构建
./build_ipa.sh
```

本项目不提供可用服务密钥，也不保证任意 Google Cloud API key 能访问 Antigravity Remote。配置不替代 Google 登录、账号权限或服务授权。没有配置时构建可以成功，原生请求会在认证和联网前提示「此构建未配置 Remote 服务密钥，请配置本机 Secrets.xcconfig 后重新构建。」，不会使用内置后备密钥。

**不要上传 `Secrets.xcconfig`、真实密钥或包含真实配置的安装包及构建产物。** 构建时注入 App 的值可以从安装包提取；本地忽略文件不等于安装包中的秘密存储。默认 CI 不提供服务密钥，其 Artifact 不能直接用于原生连接。

## 检查与测试

```bash
python3 scripts/audit_protocol.py
./scripts/test_routes.sh
./scripts/test_native.sh
```

模拟器测试默认选择可用的小屏 iPhone，也可用 `SIMULATOR_ID=<UDID> ./scripts/test_native.sh` 指定设备。CI 工作流执行协议检查、测试和无证书构建，并保存 IPA 与日志 Artifact；实际运行结果以仓库 Actions 为准。

测试覆盖协议编解码、分块流、状态合并、认证、写操作保护、缓存、深度链接和界面渲染。**合成样本与模拟器测试不等同于真实后端或 iOS 16 真机验收。** 各项结果见 [0.4.8 验收记录](docs/VALIDATION-0.4.8.md)。

## 数据与安全边界

- 登录使用本 App 的 `WKWebsiteDataStore.default()`；必要的服务 Cookie 保存在 Keychain，请求认证头按当前 Cookie 动态生成，不保存固定 Authorization 快照，也不读取 Safari 的登录信息。
- 原生认证请求固定到对应 Google Remote 服务，不向自定义网页地址或重定向目标转发凭据。
- 草稿按登录会话、电脑和会话隔离，存放于受文件保护且排除备份的本地目录。消息切换缓存只在内存中保留，具有数量、大小和时效限制。
- 发送、停止或审批结果不明确时保留手动核对入口，不自动重发。审批提交前必须重新读取对应步骤，校验来源、作用域与完整 SHA-256 指纹。
- 「退出登录并清除本地数据」清理本 App 的凭据、草稿、待确认发送记录及待处理跳转，不删除 Windows 上的项目和会话。

提交 Issue 或诊断材料前，请移除 API key、Cookie、Authorization、账号信息、电脑标识及私人消息；不要提交本地服务配置、含凭据的安装包或抓包。

## 当前限制

- 接入的是官方 Remote 网页使用的内部接口，服务端更新可能导致不兼容；协议字段来源和固定版本见 [Protocol/SOURCES.md](Protocol/SOURCES.md)。
- Google 可能拒绝嵌入式 WebKit 登录；设置 Safari UA 不保证能通过。当前未接入 `ASWebAuthenticationSession`。
- 不包含文件编辑、Git 操作、交互终端或 WebRTC。Markdown 不支持 HTML 表格、合并单元格或数学公式。
- 额度只反映所选电脑返回的数据，不推算 token、费用或跨电脑合计。首页分批展示是本地优化，并非后端摘要分页。
- 缓存不是离线操作模式。读取缓存后仍需同步才能执行写操作；过期、内存回收或轨迹变化时可能重新加载。阅读位置按消息恢复，不保证长消息内部的精确像素位置。

## 开发与许可

[架构与关键代码](docs/ARCHITECTURE.md) · [协议来源与再生成](Protocol/SOURCES.md) · [设计系统](docs/design/DESIGN-SYSTEM.md)

自有代码采用 [MIT License](LICENSE)。SwiftProtobuf 采用 Apache 2.0 with Runtime Library Exception，见 [第三方与许可范围](ThirdPartyNotices/README.md)。插画及品牌素材不包含在代码的 MIT 授权内，使用条件见 [素材说明](docs/MASCOT-ASSET.md)；Google 名称与标识的权利归其各自权利人。
