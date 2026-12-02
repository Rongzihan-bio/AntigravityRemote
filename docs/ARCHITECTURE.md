# 架构与关键代码

本文描述 AntigravityRemote 0.4.8 的实现边界。界面使用 SwiftUI，登录使用 WebKit；原生请求通过 Google Remote 中转到所选电脑。唯一第三方运行依赖为 SwiftProtobuf 1.41.0。

## 代码入口

以下路径相对于 `AntigravityRemote/`：

| 模块 | 主要文件 | 职责 |
| --- | --- | --- |
| 视觉系统 | `Design/DesignTokens.swift`、`Design/Components.swift` | 语义颜色、字体、材质、通用控件及辅助功能适配 |
| 认证 | `Native/AuthSessionManager.swift` | WebKit Cookie、Keychain、动态认证头、退出与失效状态 |
| 请求与流 | `Native/RemoteClient.swift` | 外层 RPC、中转目标、内层请求与响应类型 |
| 主状态 | `Native/ClientSessionStore.swift`、`Native/ConversationState.swift` | 当前会话、初始快照、增量合并及写操作状态 |
| 首页与聊天 | `Native/NativeClientView.swift`、`Native/NativeChatView.swift` | 电脑与项目选择、目录、消息流、输入区 |
| 登录与诊断 | `Native/NativeRootView.swift`、`Native/SessionStore.swift` | 登录页面与四项只读链路检查 |
| 切换缓存 | `Native/ConversationCache.swift`、`Native/ChatTranscript.swift` | 有界内存快照、历史保留、消息级阅读锚点 |
| 侧边聊天 | `Native/SideChatNavigation.swift`、`Native/ChatSwitcherSheet.swift`、`Native/SideChatEdgeGesture.swift` | 已有侧聊关联、选择与右边缘手势 |
| 额度 | `Native/QuotaStore.swift`、`Native/ComposerQuotaPresentation.swift`、`Native/ComposerQuotaView.swift`、`Native/QuotaView.swift` | 共用只读查询、模型组映射、输入栏与详情 |
| Markdown | `Native/MarkdownDocument.swift`、`Native/MarkdownRendering.swift` | 块级解析、表格布局、原生可选富文本及主题更新 |

协议投影、来源清单和字段审计位于 [`Protocol/`](../Protocol/)。集成测试位于 [`Tests/Integration/`](../Tests/Integration/)，独立深度链接测试位于 [`Tests/RouteTests.swift`](../Tests/RouteTests.swift)。

## 认证与传输

`AuthSessionManager` 复用 `WKWebsiteDataStore.default()`，从服务 Cookie 构造带时间戳的认证头。Cookie 内存快照有效且未标脏时不重复读取 WebKit 或写 Keychain；恢复登录、Cookie 变更、服务端 Set-Cookie 和登录完成时同步，内容相同的快照不重复落盘。

Cookie I/O 串行执行。退出先阻止新请求并等待既有 I/O，再清理持久数据；`epoch` 使旧请求和回调失效，避免退出后重新写回凭据。401 / RPC 16 进入登录失效状态。账号分区依据登录会话 Cookie 的 SHA-256，而非 Google 账号 ID；Cookie 轮换可能形成新分区，旧草稿不会自动迁移。

传输分为三层：

1. `ListInstances`、`ProxyCommand`、`StreamProxyCommand` 使用外层 Google RPC。其 JSON+protobuf 为按字段号排列的 JSPB 数组，不是标准 protobuf JSON。
2. 中转请求明确携带目标电脑、内部 RPC 路径、载荷及请求头。内层普通请求使用 protobuf，流使用 Connect 帧。
3. 解码后的类型交给状态层，界面不处理 Cookie 或原始网络帧。

`OuterRPCCodec` 处理外层封装，不能用普通 SSE 或 gRPC 解析器替换。`ChunkedHTTPStream` 按网络分块读取、执行字节预算与取消；`BoundedHTTPTransport` 复用普通请求连接；`RemoteUnaryDecoder` 在独立 actor 解码。精确线格式、来源版本与校验值见 [协议说明](../Protocol/SOURCES.md)。

## 目录、历史与实时状态

首页持续消费 `JetboxSubscribeToSummaries`，合并更新与删除；首批摘要不代表完整目录。完整目录保留侧聊等子会话，首页仅派生普通主会话。项目优先按明确的 `project_id` 归组；缺失时才使用兼容匹配，不通过路径前缀猜测归属。

首页先显示 30 个会话，再按 30 个展开；这是本地显示范围，搜索覆盖已获取的摘要，并不限制后端下载量。电脑列表缓存 30 秒，项目和模型缓存 5 分钟；主动刷新绕过缓存。项目或模型加载失败不阻止进入已有会话。

打开聊天直接等待状态流的最近 50 个步骤，不先串行读取全量历史。步骤包括用户消息、回复及工具调用，不等于 50 轮对话。补历史使用已核对的流切片字段，每次最多 50 个步骤；只填补缺失内容，不覆盖较新的实时步骤。不存在的后端分页参数不能添加到请求中。

首次步骤等待超时、正常结束、取消和意外断流分别处理。只读断流可退避重连；切换会话取消旧订阅，后台返回重新核对。回调通过作用域和代际检查，不能写入另一个聊天。

## 写操作保护

文字、附件、模型选择和待确认发送记录按登录会话、电脑、会话隔离。消息提交携带客户端消息标识；发送或停止结果不明确时先核对服务端，不自动重发。手动重发需要明确确认。

审批票据绑定账号会话、电脑、会话、轨迹、步骤索引及完整步骤指纹。提交前读取对应的最新步骤，同时比较当前展示状态和完整 SHA-256（包含未知字段）；有来源元数据时按真实来源提交，而非用展示位置替代。请求变化、来源缺失或无法确认新鲜度时不提交。权限授权只支持本次；未知交互交由电脑端处理。

问答输入按问题及选项内容保持视图身份，无关元数据更新不清空编辑内容；问题变化则重置并提示。提交失败不会强制断开聊天。以上检查适用于主会话、侧聊和缓存恢复，不能因界面优化而跳过。

## 侧聊、缓存与导航

侧聊目录使用父会话 annotations 中已有的 ID / 标题，状态、发送、停止和审批复用普通会话接口。不会创建副本或调用 PC 窗口聚焦接口。主会话右边缘手势进入最近选择的侧聊；标题仍提供按钮入口。键盘输入、模态展示、写操作或停止待核对时阻止手势切换，表格及代码内部滑动继续用于阅读。

显示快照按登录会话、电脑、会话 ID 独立缓存：

| 限制 | 默认值 |
| --- | --- |
| 会话数量 | 最多 6 个 |
| 数据时效 | 10 分钟，读取缓存不会延长 |
| 估算总大小 / 单会话 | 24 MiB / 4 MiB |
| 每快照步骤 | 最多 400 个 |

缓存只在内存保存消息、已载入历史和预算内产物，不新增凭据或待确认写操作副本。超限按最近最少使用淘汰；内存警告清理非活动缓存，登录流程或退出清理旧作用域。预算是序列化大小加开销估算，不是整个 App 的内存上限。

切换先显示缓存，再启动目标聊天唯一的订阅。界面区分缓存同步中与实时连接；未取得新步骤快照前保留草稿编辑，写操作等待同步。缓存审批须其具体步骤重新取得新鲜度，仍执行提交前校验。轨迹明确且一致时保留此前历史，轨迹改变或未知时不沿用旧历史。

阅读位置记录顶部可见步骤的稳定索引和是否位于底部。恢复粒度为消息，锚点裁剪、过期或轨迹变化时可能无法恢复。深度链接未登录或写操作未确认时先保存待处理路由，数据就绪后导航。

## 额度与阅读渲染

额度由所选电脑返回，输入栏与详情共用只读查询和 60 秒内存缓存；有可见观察者时每分钟检查，全部离开前台后停止观察。主动刷新传递已核对的 `force_refresh`。模型组与时间窗不能按响应顺序猜测；百分比、原始数量、缺失、禁用和真实零值分别呈现，重置时间到达也不自行恢复为 100%。

Markdown 先解析为段落、标题、列表、引用、代码与表格块。表格各行共用列宽，单元格自动增高，单列不超过视口宽度，整表可横向滚动。原生 `UITextView` 保留选择与链接，系统外观或字体变化时在同一视图重建语义属性，避免已解析文本保留旧颜色。仅 HTTP(S) 链接可交互；不执行 HTML。

## 验证范围

普通构建使用已提交的生成类型；协议更新需同时更新投影、生成 Swift、来源清单及固定依赖版本，并运行字段审计。成功列表、历史、额度和流测试主要使用合成响应；匿名认证错误样本不能证明成功链路。测试通过、真实后端验证和真机验收应分别记录，不互相替代。
