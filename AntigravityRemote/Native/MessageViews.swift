import SwiftUI

struct AgentMessageView: View {
    @ObservedObject var store: SessionStore
    let index: UInt32
    let step: AgentStep
    @Binding var preview: DraftImage?
    var availableWidth: CGFloat = 560
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var expanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if step.hasUserInput {
                VStack(alignment: .trailing, spacing: 10) {
                    if !step.userInput.displayText.isEmpty {
                        Text(step.userInput.displayText).font(.body).lineSpacing(5).textSelection(.enabled)
                            .padding(16).background(AGTheme.inset, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(AGTheme.border, lineWidth: 1))
                            .accessibilityLabel("你说：" + step.userInput.displayText)
                    }
                    MessageImageGrid(images: userImages, preview: $preview)
                }.frame(maxWidth: min(availableWidth * 0.82, 540), alignment: .trailing).frame(maxWidth: .infinity, alignment: .trailing)
            } else if step.hasPlannerResponse {
                Text("ANTIGRAVITY").font(AGTheme.mono(.caption2, weight: .semibold)).tracking(0.4).foregroundStyle(AGTheme.secondary)
                NativeMarkdown(text: step.plannerResponse.modifiedResponse.isEmpty ? step.plannerResponse.response : step.plannerResponse.modifiedResponse)
                MessageImageGrid(images: mediaImages(step.plannerResponse.media), preview: $preview)
            } else if step.hasNotifyUser {
                NativeMarkdown(text: step.notifyUser.notificationContent)
            } else if step.hasRunCommand {
                VStack(alignment: .leading, spacing: expanded ? 12 : 0) {
                    Button { withAnimation(AGTheme.motion(reduced)) { expanded.toggle() } } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "terminal").symbolRenderingMode(.hierarchical).foregroundStyle(AGTheme.secondary).accessibilityHidden(true)
                            Text(step.metadata.toolSummary.isEmpty ? command : step.metadata.toolSummary).font(AGTheme.mono(.callout)).lineLimit(expanded ? nil : 2).frame(maxWidth: .infinity, alignment: .leading)
                            VStack(spacing: 2) {
                                AGStatusMark(status: step.status == 3 ? .complete : step.status == 7 ? .error : step.status == 9 ? .waiting : .running)
                                Text(step.status == 3 ? "完成" : step.status == 7 ? "失败" : step.status == 9 ? "待处理" : "运行中").font(.caption2).foregroundStyle(AGTheme.secondary)
                            }
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2).foregroundStyle(AGTheme.secondary).accessibilityHidden(true)
                        }.frame(minHeight: 44)
                    }.buttonStyle(AGQuietButtonStyle()).accessibilityValue(expanded ? "已展开" : "已折叠")
                    if expanded {
                        CodeBlock(code: command, language: "shell")
                        let output = step.runCommand.combinedOutput.full.isEmpty ? step.runCommand.combinedOutput.truncated : step.runCommand.combinedOutput.full
                        if !output.isEmpty { CodeBlock(code: output, language: "输出") }
                    }
                }.padding(12).agSurface(radius: 16)
            } else {
                HStack(spacing: 8) {
                    AGStatusMark(status: step.status == 3 ? .complete : step.status == 7 ? .error : .idle)
                    Text(step.metadata.toolSummary.isEmpty ? "工具步骤 \(index + 1)" : step.metadata.toolSummary).font(.callout).foregroundStyle(AGTheme.secondary)
                }.accessibilityElement(children: .combine)
            }
            if step.hasError {
                Label(step.error.userErrorMessage.isEmpty ? step.error.shortError : step.error.userErrorMessage, systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(AGTheme.danger).textSelection(.enabled).padding(12).agSurface(radius: 12)
            }
            if step.status == 9, step.hasRequestedInteraction, let scope = store.scope {
                ApprovalCard(store: store, ticket: ApprovalTicket(scope: scope, trajectory: store.state.trajectoryID, index: index, step: step), step: step)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var command: String {
        let run = step.runCommand
        return !run.proposedCommandLine.isEmpty ? run.proposedCommandLine : !run.commandLine.isEmpty ? run.commandLine : ([run.command] + run.args).joined(separator: " ")
    }
    private var userImages: [DraftImage] {
        step.userInput.images.compactMap { image in
            guard let bytes = Data(base64Encoded: image.base64Data), UIImage(data: bytes) != nil else { return nil }
            return DraftImage(data: bytes, name: image.caption.isEmpty ? "图片" : image.caption)
        } + mediaImages(step.userInput.media)
    }
    private func mediaImages(_ media: [Agremote_Validation_Media]) -> [DraftImage] {
        media.compactMap { item in
            let bytes = item.inlineData.isEmpty ? item.thumbnail : item.inlineData
            guard item.mimeType.hasPrefix("image/"), UIImage(data: bytes) != nil else { return nil }
            return DraftImage(data: bytes, name: item.displayName.isEmpty ? "图片" : item.displayName)
        }
    }
}

private struct MessageImageGrid: View {
    let images: [DraftImage]
    @Binding var preview: DraftImage?
    var body: some View {
        if !images.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 320), spacing: 10)], alignment: .leading, spacing: 10) {
                ForEach(Array(images.enumerated()), id: \.offset) { _, item in
                    if let value = UIImage(data: item.data) {
                        Button { preview = item } label: {
                            Image(uiImage: value).resizable().scaledToFit().frame(maxHeight: 250).clipShape(RoundedRectangle(cornerRadius: 14))
                        }.accessibilityLabel("预览图片：" + item.name)
                    }
                }
            }
        }
    }
}

struct CodeBlock: View {
    let code: String
    var language = "代码"
    var lineNumbers = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(language.isEmpty ? "代码" : language).font(AGTheme.mono()).foregroundStyle(AGTheme.terminalMuted).lineLimit(2)
                Spacer(minLength: 4)
                AGCopyButton(text: code, terminal: true)
            }.padding(.horizontal, 14)
            Rectangle().fill(AGTheme.terminalBorder).frame(height: 1)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    if lineNumbers {
                        Text((1...max(1, code.components(separatedBy: "\n").count)).map(String.init).joined(separator: "\n"))
                            .foregroundStyle(AGTheme.terminalMuted).multilineTextAlignment(.trailing).accessibilityHidden(true)
                    }
                    Text(code).foregroundStyle(AGTheme.terminalText).textSelection(.enabled)
                }.font(AGTheme.mono(.callout)).lineSpacing(5).fixedSize(horizontal: true, vertical: false).padding(16)
            }
        }.background(AGTheme.terminal, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(AGTheme.terminalBorder, lineWidth: 1))
    }
}

struct ApprovalCard: View {
    @ObservedObject var store: SessionStore
    let ticket: ApprovalTicket
    let step: AgentStep
    @State private var requestUpdated = false
    private var phase: ApprovalPresentation.Phase? { store.approvalPhase?.ticket.id == ticket.id ? store.approvalPhase?.phase : nil }
    private var questionIdentity: String { QuestionDraftIdentity.editorID(ticket: ticket, questions: step.requestedInteraction.askQuestion.questions) }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("需要你的处理", systemImage: "hand.raised").font(.headline).foregroundStyle(AGTheme.warning)
            Text("\(store.instanceName) · 步骤 \(ticket.index + 1)").font(AGTheme.mono()).foregroundStyle(AGTheme.secondary)
            if let phase { ApprovalPhaseLabel(phase: phase) }
            if requestUpdated { NoticeView(text: "问题或选项已更新，请重新核对并回答。", tone: .warning) { requestUpdated = false } }
            switch step.requestedInteraction.kind {
            case .runCommand:
                let command = step.runCommand.proposedCommandLine.isEmpty ? step.runCommand.commandLine : step.runCommand.proposedCommandLine
                CodeBlock(code: command.isEmpty ? ([step.runCommand.command] + step.runCommand.args).joined(separator: " ") : command, language: "shell")
                if !step.runCommand.cwd.isEmpty { AGMetadata(title: "工作目录", value: step.runCommand.cwd) }
                decisionButtons(canAllow: !command.isEmpty || !step.runCommand.command.isEmpty) { allow in
                    var value = Agremote_Validation_RunCommandAnswer(); value.confirm = allow; return .runCommand(value)
                }
            case .permission(let spec):
                AGMetadata(title: "操作类型", value: spec.actionDescription.isEmpty ? spec.resource.action : spec.actionDescription)
                AGMetadata(title: "目标", value: spec.resource.target)
                if !spec.reason.isEmpty { Text(spec.reason).font(.callout).foregroundStyle(AGTheme.secondary) }
                decisionButtons(canAllow: !spec.resource.target.isEmpty && (spec.approvalScopeFilter.isEmpty || spec.approvalScopeFilter.contains(1))) { allow in
                    var value = Agremote_Validation_PermissionAnswer(); value.allow = allow; value.scope = 1; return .permission(value)
                }
            case .filePermission(let spec):
                AGMetadata(title: "文件路径", value: spec.absolutePathUri)
                decisionButtons(canAllow: !spec.absolutePathUri.isEmpty) { allow in
                    var value = Agremote_Validation_FilePermissionAnswer(); value.allow = allow; value.scope = 1; value.absolutePathUri = spec.absolutePathUri; return .filePermission(value)
                }
            case .approvalInteraction:
                let details = !step.metadata.toolAction.isEmpty ? step.metadata.toolAction : !step.metadata.toolSummary.isEmpty ? step.metadata.toolSummary : step.notifyUser.notificationContent
                Text(details.isEmpty ? "此审批缺少可展示的具体内容，请在电脑端检查。" : details)
                decisionButtons(canAllow: !details.isEmpty) { allow in var value = Agremote_Validation_ApprovalAnswer(); value.confirm = allow; return .approvalInteraction(value) }
            case .askQuestion(let spec):
                QuestionResponseView(questions: spec.questions, busy: store.mutationBusy || store.pendingStop != nil || phase == .submitted, phase: phase) { answer in store.approve(ticket, answer: .askQuestion(answer)) }.id(questionIdentity)
            case nil:
                Label("此请求请前往电脑端处理。", systemImage: "desktopcomputer").font(.callout).foregroundStyle(AGTheme.secondary).padding(12).background(AGTheme.inset, in: RoundedRectangle(cornerRadius: 12))
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(AGTheme.surface, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(AGTheme.warning.opacity(0.65), lineWidth: 1.5))
            .shadow(color: AGTheme.warning.opacity(0.07), radius: 12, y: 4)
            .onChange(of: questionIdentity) { _ in requestUpdated = true }
    }
    private func decisionButtons(canAllow: Bool, answer: @escaping (Bool) -> Agremote_Validation_Interaction.OneOf_Answer) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack { reject(answer); allow(canAllow, answer) }
            VStack { reject(answer); allow(canAllow, answer) }
        }.disabled(store.mutationBusy || store.pendingStop != nil || phase == .submitted)
    }
    private func reject(_ answer: @escaping (Bool) -> Agremote_Validation_Interaction.OneOf_Answer) -> some View {
        Button(role: .destructive) { store.approve(ticket, answer: answer(false)) } label: { Text("拒绝").frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(AGButtonStyle(destructive: true))
    }
    private func allow(_ enabled: Bool, _ answer: @escaping (Bool) -> Agremote_Validation_Interaction.OneOf_Answer) -> some View {
        Button { store.approve(ticket, answer: answer(true)) } label: { ApprovalActionLabel(title: "允许本次", phase: phase).frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(AGButtonStyle(primary: true, showsProgress: phase != nil)).disabled(!enabled)
    }
}

private struct QuestionResponseView: View {
    let questions: [Agremote_Validation_Question]
    let busy: Bool
    var phase: ApprovalPresentation.Phase?
    let submit: (Agremote_Validation_QuestionAnswer) -> Void
    @State private var selections: [Int: Set<String>] = [:]
    @State private var written: [Int: String] = [:]
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                Text(question.question).font(.headline)
                ForEach(question.options, id: \.id) { option in
                    Button {
                        let selected = selections[index]?.contains(option.id) ?? false
                        if !question.isMultiSelect { selections[index] = [] }
                        if !selected { selections[index, default: []].insert(option.id) } else { selections[index]?.remove(option.id) }
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: selections[index]?.contains(option.id) == true ? (question.isMultiSelect ? "checkmark.square.fill" : "largecircle.fill.circle") : (question.isMultiSelect ? "square" : "circle")).padding(.top, 2).accessibilityHidden(true)
                            Text(option.text).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                        }.font(.callout).padding(12).frame(minHeight: 44)
                            .foregroundStyle(AGTheme.text)
                            .background(selections[index]?.contains(option.id) == true ? AGTheme.accent.opacity(0.11) : AGTheme.inset.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(selections[index]?.contains(option.id) == true ? AGTheme.accent : Color.clear, lineWidth: 1.5))
                    }.buttonStyle(AGQuietButtonStyle()).accessibilityAddTraits(selections[index]?.contains(option.id) == true ? .isSelected : [])

                }
                TextField("补充回答", text: Binding(get: { written[index] ?? "" }, set: { written[index] = $0 }), axis: .vertical).padding(12).background(AGTheme.inset, in: RoundedRectangle(cornerRadius: 12)).accessibilityLabel("回答：" + question.question)
            }
            ViewThatFits(in: .horizontal) {
                HStack { answerActions }
                VStack { answerActions }
            }
        }.disabled(busy)
    }
    @ViewBuilder private var answerActions: some View {
                Button { var value = Agremote_Validation_QuestionAnswer(); value.cancelled = true; submit(value) } label: { Text("取消回答").frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(AGButtonStyle())
                Button {
                    var value = Agremote_Validation_QuestionAnswer()
                    value.responses = questions.enumerated().map { index, original in
                        var question = original; question.selectedOptionIds = Array(selections[index] ?? []).sorted(); question.writeInResponse = written[index] ?? ""; return question
                    }; submit(value)
                } label: { ApprovalActionLabel(title: "提交回答", phase: phase).frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(AGButtonStyle(primary: true, showsProgress: phase != nil))
                    .disabled(questions.isEmpty || questions.indices.contains { (selections[$0]?.isEmpty ?? true) && (written[$0]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) })
    }
}

struct ApprovalPhaseLabel: View {
    let phase: ApprovalPresentation.Phase
    var body: some View {
        HStack(spacing: 8) {
            if phase == .submitted { Image(systemName: "checkmark.circle.fill").foregroundStyle(AGTheme.success).accessibilityHidden(true) }
            else { ProgressView().controlSize(.small) }
            Text(phase.title).font(.callout).foregroundStyle(AGTheme.secondary)
        }.accessibilityElement(children: .combine)
    }
}
private struct ApprovalActionLabel: View {
    let title: String
    let phase: ApprovalPresentation.Phase?
    var body: some View {
        HStack(spacing: 8) {
            if let phase, phase != .submitted { ProgressView().controlSize(.small).tint(AGTheme.onAction) }
            Text(phase.map { $0 == .verifying ? "正在核对…" : $0 == .submitting ? "正在提交…" : "已提交" } ?? title).fixedSize(horizontal: false, vertical: true)
        }
    }
}
