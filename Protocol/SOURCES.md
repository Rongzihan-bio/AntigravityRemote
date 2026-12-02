# 协议来源

核对日期 2026-11-25；iframe 2.35.1；外层公开模块 `GoogleAntigravity.en_US.Vtv7raNSJwk.2024.O`。精确 URL、大小、SHA-256 见 `source-manifest.json`。压缩脚本不附带到仓库，构建不下载。字段来自生成访问器及 iframe 内嵌 FileDescriptorProto，不是官方第三方 SDK。

## 外层协议

`/$rpc/devtools_jetski_boq_api_proto.ApiService/{ListInstances,ProxyCommand,StreamProxyCommand}`。

`ApiServicePromiseClient` 使用 `OPClientBase(options, false)`，实际为 JSPB：Content-Type `application/json+protobuf`，按字段号排列的数组，不能用标准 protobuf JSON 字段名格式替代。

- ListInstancesRequest: project=1。
- ListInstancesResponse: instances=1, max_connected_instances=2。
- InstanceDetails: uuid=1, metadata=2, status=3, status_last_updated_at=4（投影省略）。
- Metadata: name=1, version=2, supports_chunking=3, webrtc_mesh_ready=4。
- ProxyCommandRequest: target_instance_uuid=1, rpc_path=2, payload=3, headers=4。
- ProxyCommandResponse: payload=1, headers=2。
- StreamProxyCommand 复用同一对 ProxyCommand 请求/响应类型（外层生成器中的 `_.Dj` / `Ej`）。
- bytes 用 base64，map 用键值数组。OP 流为 `[[message, ...], status]`，可选安全编码 base64；不能当作 SSE 或普通 gRPC 帧。

核对的公开实现包括 OZa、PZa、GrpcClientService、RemoteControlComponent.authMetadata、OPClientBase、StreamBodyClientReadableStream、xqa。认证使用 SAPISID/1P/3P 的时间戳、Cookie 值、固定 Origin 的 SHA-1 格式。

源码不收录固定的 Google Remote 服务 API key，也不设置允许提交该值的扫描例外。默认 `build_ipa.sh` 匿名获取 manifest 中固定的 `hub.js`，核对字节数与 SHA-256 后提取唯一的 `ConfigService.API_KEY` 并在打包时注入，不执行脚本、不生成协议、不写入源码或日志。`AGREMOTE_SERVICE_CONFIG=none` 允许无配置离线打包；`local` 明确使用本地 `Config/Secrets.xcconfig`。直接 Xcode 构建仍可选加载此本机文件。实际连通性仍取决于配置适用范围、有效登录与服务权限；不能据此认为任意 Google Cloud API key 可用，或这些内部接口已获第三方 SDK 授权。

公开发布包包含来自该已校验官方资源的网页配置，可被提取，不应视为秘密。不得提交配置值、本地私有配置或个人凭据；CI 发布检查拒绝本机私有配置来源。协议来源与配置来源均保留固定版本及哈希，来源不可用或内容变化时须人工重新核对。

## 内层投影

路径 `/exa.language_server_pb.LanguageServerService/{method}`：

| 方法 | 本地投影 | 原始消息 |
| --- | --- | --- |
| GetAllCascadeTrajectories | ListConversationsRequest/Response | exa.language_server_pb.GetAllCascadeTrajectoriesRequest/Response |
| JetboxSubscribeToSummaries | SummariesRequest/Response | exa.language_server_pb.JetboxSubscribeToSummariesRequest/Response |
| GetCascadeTrajectory | HistoryRequest/Response | exa.language_server_pb.GetCascadeTrajectoryRequest/Response |
| StreamAgentStateUpdates | StateRequest/Response | exa.jetski_cortex_pb.StreamAgentStateUpdatesRequest/Response |
| GetCascadeTrajectorySteps | HistoryPageRequest/Response | exa.language_server_pb.GetCascadeTrajectoryStepsRequest/Response |
| ListProjects / ReadProjects | 同名 Request/Response | exa.language_server_pb 同名消息 |
| GetAvailableModels | ModelsRequest/Response | exa.language_server_pb.GetAvailableModelsRequest/Response |
| StartCascade | StartRequest/Response | exa.language_server_pb.StartCascadeRequest/Response |
| SendUserCascadeMessage | SendRequest | exa.language_server_pb.SendUserCascadeMessageRequest |
| CancelCascadeInvocation | StopRequest | exa.language_server_pb.CancelCascadeInvocationRequest |
| HandleCascadeUserInteraction | InteractionRequest | exa.language_server_pb.HandleCascadeUserInteractionRequest |
| ReadFile | ReadFileRequest/Response | exa.language_server_pb 同名消息 |

ConversationSummary 对应 exa.jetski_cortex_pb.CascadeTrajectorySummary；Trajectory/Step 对应 gemini_coder 同名消息；UserInput/PlannerResponse 对应 exa.cortex_pb.CortexStepUserInput/CortexStepPlannerResponse；TextItem 对应 exa.codeium_common_pb.TextOrScopeItem；Slice/StateUpdate 对应 exa.jetski_cortex_pb 同名消息。

`.proto` 保留本地 agremote.validation 名称，0.4.4 扩展为 85 个内层消息映射、266 个字段；枚举投影为 int32，未用字段作为 SwiftProtobuf unknown fields 保留。`projection-map.json` 记录本地/原始名称。`upstream-fields.json` 仅保存官方内嵌描述中的对应字段结构及 map entry，未包含前端实现。`python3 scripts/audit_protocol.py` 离线核对字段号、标量/消息类型、重复属性、map 的键/值类型；也接受完整研究描述文件路径。此检查证明字段结构一致，不证明后端运行时行为已验收。

0.4.3 项目分组修复继续核对同一份 SHA-256 固定的 2.35.1 源码。官方 `subscribeToSummaries` 使用 `JetboxSubscribeToSummaries({})` 获取本地电脑的完整摘要增量流；`GetAllCascadeTrajectories` 出现在诊断实现中，不作为首页项目目录。请求 `backend=2` 是字段号，不是取值：本地默认请求不设 backend，未启用 cloud/enterprise 的额外订阅。响应 `updates=1` 为 map、`deletes=2` 为 repeated string；参考 `H7a` 持续合并覆盖/删除，不能把第一条响应当作完整列表。每次重连创建新 map，沿用既有 StreamProxyCommand 外层及 Connect 内层帧。

官方分组函数 `sra` / `ura` 读取 `CascadeTrajectorySummary.trajectory_metadata=17` 中的 `project_id=18`、`environment_id=19`，`outside-of-project` 表示无项目。旧实现缺失这些字段。0.4.3 以明确 project_id 为准，仅在缺失时兼容 ProjectConversations ID 表、项目及环境资源中的文件夹 URI；Windows file URI 编码、盘符大小写、分隔符做一致化，完整路径相等才匹配，不做路径前缀归组。根会话筛选参考 `Tl` / `$l`，排除 parent_conversation_id、battle fork、隐藏来源及 SIDE_QUESTION=22 / COMMIT_MESSAGE_GENERATION=23（数值由同一内嵌 EnumDescriptorProto 核对）。标题优先使用 annotations.title。普通构建不下载或生成协议，OuterRPCCodec、聊天状态流和写操作实现均未修改。新摘要流成功行为仍须设备验收；仓库测试使用合成响应。

文字使用 TextOrScopeItem.text **字段 1**；descriptor 的 type=9 表示 string，不能误当字段编号。图片发送使用 SendUserCascadeMessageRequest.media=14、Media.inline_data=2，与 2.35.1 网页调用一致；images=6 仅保留兼容解码定义。client_message_id=29 用于不明确发送结果的核对。模型配置使用 planner_config.requested_model/model_name；启动和交互携带 RemoteControlDetails。

实时订阅使用 `initial_steps_page_bounds.start_index=-50`、不设置 end，跟随末尾移动范围；`trajectory_verbosity=2` 对应 PROD_UI。StepsUpdate.indices 是绝对步骤编号；按 total_length 截断并覆盖相同编号，补页不覆盖较新的流更新。GenericStep 的 Any 包装只在 type_url 明确为 gemini_coder.Step 时解码，保留原 wrapper/未知字段用于审批内容指纹。

0.4.1 根据同一份固定描述与公开前端核对加载范围，无协议再生成：普通打开会话直接消费上述流式初始快照，取消之前先调用 `GetCascadeTrajectory` 的串行等待。补页使用短期 `StreamAgentStateUpdates`，在 `initial_steps_page_bounds` 中设置绝对 `start_index` / `end_index_exclusive`，范围不超过 50；收到第一条带步骤的匹配更新后取消。合并时只填补缺失步骤，不回退实时状态或覆盖新版本内容。真实设备上的补页行为仍需验收。诊断及发送/审批的必要结果核对继续保留原有读取方法。

已固定的 `GetAllCascadeTrajectoriesRequest` 仅有 `exclude_subtrajectories`，没有分页字段；`GetCascadeTrajectoryStepsRequest` 有 `step_offset`，没有数量上限。首页 30 项分批展示是本地呈现优化，不能宣称是后端摘要分页。模型请求使用默认 `force_refresh=false`，避免普通导航强制刷新服务端提供商目录。

审批对应 RequestedInteraction/CascadeUserInteraction 的命令、文件权限、权限、问答、确认变体；权限 scope=1 为本次。审批绑定账号会话、电脑、会话、trajectory、step index 及完整步骤序列化指纹。未识别的类型不猜测提交格式。

0.4.4 核对同一固定 main.js 的 `N4`、问题提交回调及各交互 renderer：交互请求使用 `CortexStepMetadata.source_trajectory_step_info=20` 中的真实 `cascade_id=4`、`trajectory_id=1`、`step_index=2`，不能始终用当前显示的会话/轨迹/行号替代。新增 SourceStep 投影映射至 `exa.cortex_pb.SourceTrajectoryStepInfo`；未使用的 metadata_index=3 保留为 unknown field。有来源元数据但缺少必需 ID 时阻止提交；完全缺少来源元数据的旧摘要保留原有目标回退，并同样校验完整指纹。

提交前的历史新鲜度检查改为当前显示步骤的单步 `StreamAgentStateUpdates` 切片（现有 start_index / end_index_exclusive），与展示使用相同 PROD_UI 投影、窗口索引和解析路径。仍同时比较新读取步骤及当前实时步骤的完整 SHA-256（含未知字段）和绑定身份；不删除指纹，也不只比较问题文字。校验后用来源标识提交一次 HandleCascadeUserInteraction。问答载荷仍为 AskQuestionInteraction.responses=1 / cancelled=2；选项、补充文字与跳过字段按原定义发送，无协议猜测或自动重发。真实失败响应尚未收集，因此两条历史读取路径之间的具体字节差异未声称已抓包证明。

实时连接及短期切片增加 20 秒首批步骤等待期限；摘要流首批也有同样期限。收到有效初始数据后撤销计时器，避免用户阅读/回答时被首屏计时器打断。长期流的 HTTP 无数据等待改为 300 秒；正常结束、任务取消与无初始状态分别处理，OuterRPCCodec 和帧解析规则不变。

unary 为 application/proto；流为 application/connect+proto，1 字节 flags + 4 字节网络序长度 + payload。flags=0 为 protobuf，2 为 JSON 结束；其他 flags 报错。未收到结束帧的断流报错；第一条匹配状态后主动取消是诊断探测的预期行为。事实来源 iframe cSd、dSd、nSd。原生 URLSessionDataDelegate 按网络分块递增解析；0.3.1 使用字节预算控制暂停/恢复，独立 actor 解码；每帧独立检查长度，缓冲硬上限超出时明确报错，不静默丢帧。只读断流重新取快照，写操作不自动重试。

## 样本

`Fixtures/anonymous-list-instances.hex` 是 2026-11-25 07:00:10 UTC 匿名发送空 protobuf 得到的真实 HTTP 401 google.rpc.Status，code=16；只证明入口及认证要求。未保存账号数据或凭据。成功列表、历史和流的测试样本均为合成，不代表真实后端通过。

`Fixtures/anonymous-list-instances.jspb` 为同日 09:35:25 UTC 发送 `application/json+protobuf` / `[]` 得到的真实 HTTP 401 JSPB 状态，code=16。两种真实匿名错误样本均纳入单元测试。用户已反馈 0.2 包的列表/历史/只读状态流及重启恢复成功，随后确认 0.3 的文字、图片发送和 0.3.1 持续流式回复正常。成功流尚无已脱敏的真实样本；用户设备上的成功反馈与仓库内合成样本须区分。用户还确认停止指令在 Windows 生效，并于 2026-11-26 确认 0.3.2 手机停止反馈与状态恢复正常；审批仍待真实验收。

## 再生成

生成器与运行库都固定 SwiftProtobuf 1.41.0，commit 见 manifest；本次 protoc 使用官方 36.2 macOS arm64。

```bash
git clone --branch 1.41.0 --depth 1 https://github.com/apple/swift-protobuf.git /tmp/swift-protobuf-1.41.0
cd /tmp/swift-protobuf-1.41.0
swift build -c release --product protoc-gen-swift
# 回到项目根目录，另行安装 protoc 后：
PROTOC_GEN_SWIFT=/tmp/swift-protobuf-1.41.0/.build/release/protoc-gen-swift ./scripts/generate_protocol.sh
```

提交 proto、生成 Swift、manifest、Package.resolved。协议升级必须核对真实响应；不要提交个人抓包或登录数据。

0.3.1 文字显示核对：公开 main.js 中 `fy` 优先使用 items，`hQa` 按序连接文字块，缺失时回退 userResponse。本地另保留 query 作为更旧数据的后备，三者不是三条独立消息。


## 0.4.6 额度查询（2026-12-01 核对）

重新获取 [main.js 2.35.1](https://antigravity.static.usercontent.goog/web/2.35.1/main.js)，SHA-256 仍为 `f039eca519f153aeac9a0f1d10abc7afd8ff4b8009ef78d684669a3c7955f54d`，没有更新现有协议版本。解码其中 98 个 FileDescriptorProto（3426 个消息），对照 language-server 服务描述与前端 `retrieveUserQuotaSummary` 调用。

- 内部 RPC：`/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary`，仍通过原有 `ProxyCommand` 中转。
- 外层 language-server 请求的 `request` 是字段 1，官方网页调用未设置；只投影 `force_refresh: bool = 2`，不虚构项目、账号或分页参数。
- language-server 响应的 `response = 1` 包装 cloud-code 的 `RetrieveUserQuotaSummaryResponse`。
- summary：`buckets = 1`、`groups = 2`、`description = 3`；不使用的 model_availabilities map（字段 4）作为未知字段保留。
- group：`buckets = 1`、`display_name = 2`、`description = 3`。
- bucket：`bucket_id = 1`、`display_name = 2`、`window = 3`；oneof remaining 为 `remaining_fraction: float = 4` / `remaining_amount: int64 = 5`；`reset_time: Timestamp = 6`、`description = 7`、`disabled = 8`。

`WireTime` 与 Timestamp 的 seconds/nanos 线格式一致，继续复用。生成器和运行库均为 SwiftProtobuf 1.41.0。投影共 90 个消息、282 个字段；来源条目已写入 upstream-fields / projection-map，并更新 source-manifest 哈希。

网页 `I5a` 读取 groups/description，`dra` 只在 oneof 为 remainingFraction 时解释百分比，`XVb` 四舍五入显示。原生保留 oneof presence：未返回不同于真实零值；同时支持协议提供的剩余数量，不把百分比换算成费用。服务端 groups 优先，顶层 buckets 仅在没有 groups 时作为后备，避免重复展示。

本轮没有读取真实用户的凭据或保存成功额度抓包。协议测试的成功响应、模型组、额度数值均为合成数据；官方代码验证不等同于当前用户的真实后端验收。


## 0.4.7 已有侧边聊天（Side Question）

继续核对相同 SHA-256 的 Remote 2.35.1 `main.js`，不新增 PC 端窗口控制、创建分叉或复制会话请求。

- `exa.jetski_cortex_pb.ConversationAnnotations` 的 `side_question_cascade_ids = 17`（repeated string），`side_question_titles = 18`（map<string,string>）。原本投影只读取 title，现追加这两个字段并保留未知字段。
- 官方 `iE` / `jE`（main.js 字符偏移约 3211622）从父会话摘要 annotations 读取侧聊 ID 和标题；`Sld` / `Tld` / `$ld`（约 94226xx / 94258xx）倒序列出 ID，选中后打开 `sideQuestionView:{cascadeId:childID}`，父级 pane scope 不变。
- 官方 `sideQuestionView.Content`（约 98338xx）用 child ID 获取 `uM` / `UJ` 状态，输入组件 `ypd` 的 effectiveCascadeId 同样为 child ID。已存在的侧聊继续通过普通 `SendUserCascadeMessage`，没有单独的 side-message RPC。原生复用现有历史、状态流、发送、停止和审批链路，并按 child ID 隔离草稿。
- 现有 `JetboxSubscribeToSummaries` 已提供这些摘要。`ConversationCatalog.allConversations` / 流 decoder 保留全量；`conversations` 与 `isRoot` 继续使用官方 `Tl` 对应的首页 root 过滤规则。`trajectory_type = 22` 是 SIDE_QUESTION，23 是 COMMIT_MESSAGE_GENERATION，不能把这些项混入首页普通会话列表。也不能仅靠 parent_conversation_id 将所有 subagent 当成侧聊。
- 父 annotations ID 即使先于 child 摘要到达也需要保留；child 标题/运行状态可在后续摘要补充。annotations 的替换及 summary deletes 继续按流式完整记录语义处理，不靠本地猜测新增关联。

新增 2 个字段，投影合计 90 个消息 / 284 个字段。单元测试均为合成父/子会话，不等同于用户 PC 侧栏的真实验收。由于此次需求是手机打开已存在的侧聊，没有接入 `SendActionToChatPanel`、`SmartFocusConversation` 或任何 PC UI 聚焦接口。
