# 贡献指南

欢迎提交可复现的问题、文档改进和小范围 Pull Request。开发环境及构建步骤见
[README](README.md)，关键模块见 [架构说明](docs/ARCHITECTURE.md)。

## 修改与验证

- 用 `project.yml` 修改工程配置，再运行 `xcodegen generate`；提交共享工程与
  `Package.resolved`，不要提交 Xcode 的个人状态或构建目录。
- 保持最低 iOS 16.0 和 SwiftProtobuf 1.41.0，协议不在普通构建中重新生成。默认打包只下载已固定并校验哈希的官方资源来读取服务配置，禁止打印或提交配置值。
- 协议改动需要可核对的来源与测试。不要猜测接口或分页字段，也不要把合成响应
  描述为真实后端验收。更新生成代码时遵循 [协议说明](Protocol/SOURCES.md)。
- 保留发送 / 停止结果待确认的核对流程，以及审批的来源、历史新鲜度和 SHA-256
  指纹校验。只读重连不得导致自动重复写操作。
- UI 改动沿用 AGTheme，并检查深浅色、大字体、键盘避让和 VoiceOver。

提交前根据修改范围执行并在 PR 中说明结果：

```bash
python3 scripts/audit_protocol.py
python3 -m unittest discover -s Tests/Build -v
./scripts/test_routes.sh
./scripts/test_native.sh
./build_ipa.sh
```

## 不提交个人数据

检查 `git diff --cached`；推荐使用 Gitleaks 8.25 或更新版本扫描提交历史：

```bash
brew install gitleaks
gitleaks git --redact
```

不要提交登录 Cookie、认证头、个人抓包、真实聊天、签名证书、生成安装包或本机
绝对路径。只用合成测试数据。发现安全问题请遵循 [SECURITY.md](SECURITY.md)。

## 许可

请确认你有权提交相关代码或素材。自有代码贡献采用项目的 MIT 许可证；第三方
代码和素材须保留各自来源及许可，不能用项目许可证代替其授权。
