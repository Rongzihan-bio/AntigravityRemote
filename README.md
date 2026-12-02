# AntigravityRemote

在 iPhone 上查看和操作电脑里的 Antigravity。**非官方 SwiftUI 原生客户端**，通过 Google Remote 后端连接 Windows 上已启用的官方 Remote Control；WebKit 仅用于登录。

当前版本 **0.4.8（14）**，最低支持 **iOS 16.0**。

**源码不保存固定的 Google Remote 服务 API key。** `./build_ipa.sh` 默认匿名读取已固定版本的官方公开资源，校验 SHA-256 后提取网页服务配置并注入安装包；仍需由用户登录 Google 并具有 Remote 服务权限。发布包包含这份公开网页配置，不能将其视为秘密存储。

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

1. 将构建 Artifact / Release 中标注 **unsigned** 的 `.tipa` / `.ipa` 导入已有的 TrollStore，或使用支持相应签名方式的越狱安装器。普通未越狱设备不能直接安装无证书包。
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
dist/AntigravityRemote-unsigned.tipa
dist/SHA256SUMS
dist/build-info.json
```

`.ipa` 与 `.tipa` 的字节和 SHA-256 完全相同；扩展名不会改变签名状态。`unsigned` 表示没有 Apple 开发者证书及 provisioning profile，不等于 App Store / 普通设备可安装包。`build-info.json` 记录源码提交、版本、配置来源与源文件哈希，不记录 Key 值。

若本机存在 `ldid`，脚本会添加伪签名并校验本 App 的 Keychain entitlement；否则安装器需要使用 [`AntigravityRemote.entitlements`](AntigravityRemote/AntigravityRemote.entitlements) 签名。无需 Apple 开发者证书，但安装环境仍需支持这种包。

首次构建由 SwiftPM 获取固定版本的 SwiftProtobuf。协议类型使用仓库内生成文件，不重新生成；默认打包会额外下载一份官方 `hub.js`，仅用于读取服务配置。

### 构建时获取服务配置

默认 `AGREMOTE_SERVICE_CONFIG=official`：脚本读取 [`Protocol/source-manifest.json`](Protocol/source-manifest.json) 中 `hub.js` 的固定 HTTPS 地址，仅允许 `www.gstatic.com`，不携带 Cookie / Authorization，不跟随重定向。校验字节数和 SHA-256 后，只提取唯一的 `ConfigService.API_KEY`。来源改变或无法访问时明确失败，不使用未经核对的新网页或个人配置作为后备。

配置临时保存在被 Git 忽略、权限为 `0600` 的 `build/service-config.json`；脚本先用空值编译，再于伪签名/压缩前注入 App 的 `Info.plist`，避免将值写入 Xcode 构建日志。官方脚本正文不落盘、不执行。

可选模式：

```bash
# 默认：从固定的官方公开资源读取
./build_ipa.sh

# 不获取或注入配置：仅适用于离线验证，不能原生连接
AGREMOTE_SERVICE_CONFIG=none ./build_ipa.sh

# 私有构建：显式使用本机配置，不用于公开发布
cp Config/Secrets.example.xcconfig Config/Secrets.xcconfig
# 在本地编辑 AGREMOTE_API_KEY 后：
AGREMOTE_SERVICE_CONFIG=local ./build_ipa.sh
```

配置不替代 Google 登录、账号权限或服务授权，也不表示官方提供第三方 SDK；任意个人 Google Cloud API key 不保证兼容。直接用 Xcode 构建不会自动运行获取脚本，仍通过 [`Config/App.xcconfig`](Config/App.xcconfig) 可选加载本机配置。未配置时编译可以成功，原生请求会明确提示缺少服务配置。

## 检查与测试

```bash
python3 scripts/audit_protocol.py
python3 -m unittest discover -s Tests/Build -v
./scripts/test_routes.sh
./scripts/test_native.sh
```

模拟器测试默认选择可用的小屏 iPhone，也可用 `SIMULATOR_ID=<UDID> ./scripts/test_native.sh` 指定设备。CI 的真机打包与模拟器测试为独立任务；模拟器失败不阻止生成安装包，但会明确报告，不能把打包成功当成测试全部通过。Artifact 包含 IPA / TIPA / SHA-256 / 构建来源信息；实际运行结果以仓库 Actions 为准。


## 数据与安全边界

- 登录使用本 App 的 `WKWebsiteDataStore.default()`；必要的服务 Cookie 保存在 Keychain，请求认证头按当前 Cookie 动态生成，不保存固定 Authorization 快照，也不读取 Safari 的登录信息。
- 原生认证请求固定到对应 Google Remote 服务，不向自定义网页地址或重定向目标转发凭据。
- 草稿按登录会话、电脑和会话隔离，存放于受文件保护且排除备份的本地目录。消息切换缓存只在内存中保留，具有数量、大小和时效限制。
- 发送、停止或审批结果不明确时保留手动核对入口，不自动重发。审批提交前必须重新读取对应步骤，校验来源、作用域与完整 SHA-256 指纹。
- 「退出登录并清除本地数据」清理本 App 的凭据、草稿、待确认发送记录及待处理跳转，不删除 Windows 上的项目和会话。

提交 Issue 或诊断材料前，请移除 API key、Cookie、Authorization、账号信息、电脑标识及私人消息；不要提交本地私有配置、含个人凭据的安装包或抓包。



## 开发与许可

[架构与关键代码](docs/ARCHITECTURE.md) · [协议来源与再生成](Protocol/SOURCES.md) · [设计系统](docs/design/DESIGN-SYSTEM.md)

自有代码采用 [MIT License](LICENSE)。SwiftProtobuf 采用 Apache 2.0 with Runtime Library Exception，见 [第三方与许可范围](ThirdPartyNotices/README.md)。插画及品牌素材不包含在代码的 MIT 授权内，使用条件见 [素材说明](docs/MASCOT-ASSET.md)；Google 名称与标识的权利归其各自权利人。
