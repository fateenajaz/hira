import AppKit
import SwiftUI

enum CommandWindowState: String, Equatable {
    case idle, planning, review, running, highRisk, completed, failed, cancelled
    /// A conversational answer, clarification, or Hira-command outcome (no task involved).
    case answer

    /// Full assistant resolution: task state first, then conversation and Hira-command outcomes.
    static func resolve(isPreparing: Bool, status: TaskPlanStatus?, hasError: Bool, isThinking: Bool,
                        hasReply: Bool, hasClarification: Bool, hasNotice: Bool) -> Self {
        let task = resolve(isPreparing: isPreparing || isThinking, status: status, hasError: hasError)
        if task != .idle { return task }
        return hasReply || hasClarification || hasNotice ? .answer : .idle
    }

    static func resolve(isPreparing: Bool, status: TaskPlanStatus?, hasError: Bool) -> Self {
        if hasError || status == .failed { return .failed }
        if isPreparing { return .planning }
        return switch status {
        case .awaitingApproval: .review
        case .awaitingHighRiskApproval, .awaitingUser: .highRisk
        case .running: .running
        case .completed: .completed
        case .cancelled, .interrupted, .partiallyCompleted: .cancelled
        case .draft, .paused: .planning
        case nil: .idle
        case .failed: .failed
        }
    }
}

/// The Siri-style command surface: a glass capsule for input which, once there is something to show,
/// morphs into the answer card (close and expand controls, the question, the content, and the
/// follow-up field at the bottom). The caret glows at the real insertion point in either field.
struct CommandSurfaceView: View {
    @Bindable var controller: AgentController
    @Bindable var settings: HiraSettings
    let focus: CommandSurfaceFocus
    let onContentSize: (CGSize) -> Void
    let onDismiss: () -> Void
    @FocusState private var inputFocused: Bool
    private var expanded: Bool { focus.expanded }

    /// Settings → Advanced → Show detailed task progress.
    static func stepLineLimit(detailed: Bool) -> Int { detailed ? 3 : 1 }

    static func hasInlineRequest(_ controller: AgentController) -> Bool {
        controller.runtime.pendingAction != nil || controller.taskOrchestrator.pendingApproval != nil ||
        controller.taskOrchestrator.pendingEffectApproval != nil || controller.taskOrchestrator.pendingClarification != nil
    }

    private var windowState: CommandWindowState {
        CommandWindowState.resolve(isPreparing: controller.taskOrchestrator.isPreparing,
            status: controller.taskOrchestrator.activePlan?.status,
            hasError: controller.errorMessage != nil || controller.taskOrchestrator.errorMessage != nil,
            isThinking: controller.isThinking && controller.reply.isEmpty,
            hasReply: !controller.reply.isEmpty, hasClarification: controller.clarification != nil,
            hasNotice: controller.notice != nil || controller.voice.message != nil)
    }

    private var showsResultSurface: Bool {
        !controller.expiringChat && CommandSurfaceLayout.showsResultSurface(state: windowState,
                                                hasInlineRequest: Self.hasInlineRequest(controller))
    }

    var body: some View {
        surface
        .frame(width: CommandSurfaceLayout.windowWidth(forVisibleWidth: focus.visibleSize.width, expanded: expanded) - 2 * CommandSurfaceLayout.shadowMargin)
        .padding(CommandSurfaceLayout.shadowMargin)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { onContentSize($0) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .topLeading) {
            if let caret = focus.caretRect, inputFocused {
                CaretGlow(height: caret.height)
                    .position(x: caret.midX, y: caret.midY)
            }
        }
        .animation(.snappy(duration: 0.22), value: showsResultSurface)
        .onChange(of: showsResultSurface) { _, showing in
            if !showing { focus.expanded = false }
        }
        .onAppear { inputFocused = true }
        .onChange(of: focus.token) { inputFocused = true }
        .onExitCommand { onDismiss() }
        .task { await controller.restoreFolder() }
        .task { await controller.control.refreshStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            controller.refreshAvailability()
            controller.photos.refreshAuthorization()
            controller.productivity.refreshAuthorization()
            Task { await controller.control.refreshStatus() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            controller.runtime.cancelPendingAction()
            controller.photos.cancelPendingDeletion()
            controller.productivity.cancelPendingPlan()
            controller.control.cancelInspection()
            controller.uiAgent.stop()
            controller.taskOrchestrator.stop()
            controller.folders.endAccess()
        }
    }

    // MARK: Capsule

    private var isWorking: Bool { controller.isRunning || controller.taskOrchestrator.isPreparing }

    /// Capsule while idle; the answer card once there is something to show. One surface, one field.
    private var surface: some View {
        let isCard = showsResultSurface
        return SiriSurface(text: $controller.prompt, focus: $inputFocused, isCard: isCard, voice: controller.voice, transparency: settings.panelTransparency,
                           isDisabled: controller.isBusy && !controller.isRunning,
                           onSubmit: submit) {
            // The header spinner marks a streaming answer; while thinking, the thinking row has its own.
            SiriCardHeader(query: "", isWorking: isWorking && !controller.reply.isEmpty, expanded: expanded,
                           onClose: onDismiss, onToggleExpand: { focus.expanded.toggle() })
        } content: {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(controller.conversation.transcript.prefix(controller.transcriptStart)) { turn in
                        if turn.role == .user {
                            userMessage(turn.text)
                        } else {
                            ReplyText(reply: turn.text)
                        }
                    }
                    if !controller.lastQuery.isEmpty {
                        userMessage(controller.conversation.transcript.dropFirst(controller.transcriptStart).first?.text ?? controller.lastQuery)
                    }
                    cardContent
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.top, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.visible)

            .frame(height: expanded ? max(100, min(CommandSurfaceLayout.expandedReplyHeight, focus.visibleSize.height * 0.75 - 160)) : max(64, min(180, focus.visibleSize.height * 0.75 - 160)))
        } accessory: {
            if !isCard, let collapsed = controller.collapsedResult, controller.prompt.isEmpty {
                CollapsedResultChip(result: collapsed) { id in controller.undo(transactionID: id) }
            }
            let voice = controller.voice
            Button {
                if voice.phase == .idle {
                    let draft = controller.prompt
                    voice.start { words in controller.prompt = draft.isEmpty ? words : draft + " " + words }
                } else { voice.finish() }
            } label: {
                Image(systemName: voice.phase == .idle ? "mic" : "stop.circle.fill")
                    .font(.system(size: CommandSurfaceLayout.microphoneSize))
                    .frame(width: 30, height: 32)
            }
            .buttonStyle(.plain)
            .disabled(controller.isBusy || voice.phase == .finishing)
            .help(voice.phase == .idle ? "Dictate a request" : "Finish dictation")
            .accessibilityLabel(voice.phase == .idle ? "Start dictation" : "Finish dictation")
        }
    }

    private func userMessage(_ text: String) -> some View {
        Text(text)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    @ViewBuilder private var cardContent: some View {
        Group {
            inlineContent
            if !controller.reply.isEmpty, controller.taskOrchestrator.pendingApproval == nil {
                let reply = ReplyText(reply: controller.reply)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityRepresentation { Text(ReplyFormatting.plainText(controller.reply)) }
                reply
            }
            if let clarification = controller.clarification {
                Text(clarification.question).fontWeight(.semibold)
                if clarification.options.isEmpty {
                    Text("Type your answer below, or ask something else.").font(.callout).foregroundStyle(.secondary)
                } else {
                    ChoiceButtons(options: clarification.options, label: { ($0 as NSString).lastPathComponent }) { option in
                        controller.choose(option: option)
                    }
                }
            }
            if let message = controller.voice.message { SiriStatusRow(message: message, onDismiss: controller.voice.cancel) }
            if let notice = controller.notice {
                SiriStatusRow(message: notice, onDismiss: dismissResult)
            }
        }
    }

    @ViewBuilder private var inlineContent: some View {
        if let action = controller.runtime.pendingAction {
            Text("Hira needs approval").fontWeight(.semibold)
            Text(action.operation.summary).foregroundStyle(.secondary)
            actionButtons(stop: { controller.runtime.resolveConfirmation(id: action.id, approved: false) },
                          runTitle: "Allow Once",
                          run: { controller.runtime.resolveConfirmation(id: action.id, approved: true) })
        } else if let request = controller.taskOrchestrator.pendingEffectApproval {
            Text("Hira needs approval").fontWeight(.semibold)
            Text(request.action)
            Text(request.reason).foregroundStyle(.secondary)
            actionButtons(stop: { controller.taskOrchestrator.resolveEffectApproval(id: request.id, approved: false) },
                          runTitle: "Allow Once",
                          run: { controller.taskOrchestrator.resolveEffectApproval(id: request.id, approved: true) })
        } else if let request = controller.taskOrchestrator.pendingApproval {
            Text("Hira wants to:").fontWeight(.semibold)
            Text(request.review).foregroundStyle(.secondary).lineLimit(8)
            actionButtons(stop: { controller.taskOrchestrator.resolvePlanApproval(id: request.id, approved: false) },
                          runTitle: "Run",
                          run: { controller.taskOrchestrator.resolvePlanApproval(id: request.id, approved: true) })
        } else if let request = controller.taskOrchestrator.pendingClarification {
            // Compact choices stay inside the result surface (e.g. “report.pdf” already exists:
            // Keep Both · Replace · Skip); never a modal sheet.
            Text(request.prompt).fontWeight(.semibold)
            HStack(alignment: .top) {
                ChoiceButtons(options: request.options, label: { ($0 as NSString).lastPathComponent }) { option in
                    controller.taskOrchestrator.resolveClarification(id: request.id, selection: option)
                }
                Spacer(minLength: 8)
                Button("Stop") { controller.taskOrchestrator.resolveClarification(id: request.id, selection: nil) }
            }
        } else {
            progressContent
        }
    }

    @ViewBuilder private var progressContent: some View {
        switch windowState {
        case .planning:
            SiriStepRow(mark: .active, text: controller.statusText ?? "Thinking…")
        case .running:
            if let plan = controller.taskOrchestrator.activePlan {
                ForEach(plan.steps.sorted(by: { $0.order < $1.order })) { step in
                    SiriStepRow(mark: step.status == .completed ? .done : step.status == .running ? .active : .pending,
                        text: step.resultSummary ?? (CapabilityRegistry.capability(id: step.capabilityIdentifier)?.name
                                                     ?? step.capabilityIdentifier),
                        lineLimit: Self.stepLineLimit(detailed: settings.detailedProgress))
                }
                HStack { Spacer(); Button("Stop") { controller.taskOrchestrator.stop() } }
            }
        case .completed:
            if controller.reply.isEmpty {
                completionRow
            }
        case .failed:
            // Routine task errors stay inline under the capsule; they never become modal alerts.
            SiriStatusRow(message: readableError, onDismiss: dismissResult)
            if readableError.localizedCaseInsensitiveContains("permission") || readableError.localizedCaseInsensitiveContains("access") {
                Button("Open Privacy Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                }
            }
        case .cancelled:
            SiriStatusRow(message: "Stopped", onDismiss: dismissResult)
        case .review, .highRisk:
            Text("Waiting for your approval…").foregroundStyle(.secondary)
        case .answer, .idle: EmptyView()
        }
    }

    /// "✓ Moved 12 files to Screenshots   Undo" — Undo is right there, but quiet.
    @ViewBuilder private var completionRow: some View {
        let plan = controller.taskOrchestrator.activePlan
        let summary = plan.map { AgentController.resultSummary(for: $0, memory: controller.taskOrchestrator.memory.resolvedResources) } ?? "Done"
        let undoable = plan.flatMap { controller.undoService.transaction(id: $0.id) }
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("✓ " + summary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            if let undoable, undoable.canUndo {
                Button("Undo") { controller.undo(transactionID: undoable.id) }
                    .keyboardShortcut("z", modifiers: .command)
                    .help("Undo this change (⌘Z)")
            } else if undoable?.reversibility == .notReversible {
                Text("Not reversible").font(.caption).foregroundStyle(.secondary)
            }
            Button("Dismiss", action: dismissResult)
        }
    }

    private func dismissResult() {
        controller.dismissResult()
        inputFocused = true
    }

    private var readableError: String {
        controller.errorMessage ?? controller.taskOrchestrator.errorMessage ?? "Hira couldn't complete the task."
    }

    private func actionButtons(stop: @escaping () -> Void, runTitle: String, run: @escaping () -> Void) -> some View {
        HStack {
            Button("Cancel", action: stop)
            Spacer()
            Button(runTitle, action: run).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
    }

    private func submit() {
        guard controller.canRun, controller.voice.phase == .idle else { return }
        Task { await controller.run() }
        focus.clearTextUndo()
    }
}

/// A few short choices in one row (wrapping to a column when there are many or they are long).
private struct ChoiceButtons: View {
    let options: [String]
    let label: (String) -> String
    let choose: (String) -> Void

    var body: some View {
        let compact = options.count <= 3 && options.allSatisfy { label($0).count <= 18 }
        if compact {
            HStack(spacing: 8) { buttons }
        } else {
            VStack(alignment: .leading, spacing: 6) { buttons }
        }
    }

    @ViewBuilder private var buttons: some View {
        ForEach(options, id: \.self) { option in
            Button(label(option)) { choose(option) }.help(option)
        }
    }
}

/// Collapsed completion state inside the capsule: "✓ Moved 3 files to University  ↶".
private struct CollapsedResultChip: View {
    let result: CollapsedResult
    let undo: (UUID) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("✓ " + result.text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 240, alignment: .trailing)
            if let id = result.undoTransactionID {
                Button { undo(id) } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(.borderless)
                    .help("Undo (⌘Z)")
                    .accessibilityLabel("Undo")
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// Splits a streamed answer into prose and fenced code blocks (```swift … ```), so code reads as code
/// in the compact panel instead of showing raw Markdown fences.
enum ReplyFormatting {
    enum Segment: Equatable {
        case prose(String)
        case code(String)
    }

    static func segments(_ reply: String) -> [Segment] {
        var result: [Segment] = []
        // The model occasionally uses HTML code tags; treat <pre> as a fence and <code> as inline code.
        let normalised = reply.replacingOccurrences(of: "<pre>", with: "```").replacingOccurrences(of: "</pre>", with: "```")
            .replacingOccurrences(of: "<code>", with: "`").replacingOccurrences(of: "</code>", with: "`")
        for (index, part) in normalised.components(separatedBy: "```").enumerated() {
            if index % 2 == 1 {
                // Drop the language tag line ("python"), keep the code; an unterminated fence while
                // streaming is still shown as code.
                var lines = part.components(separatedBy: "\n")
                if let first = lines.first, !first.contains(" "), first.count <= 15 { lines.removeFirst() }
                let code = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
                if !code.isEmpty { result.append(.code(code)) }
            } else {
                let prose = part.trimmingCharacters(in: .whitespacesAndNewlines)
                if !prose.isEmpty { result.append(.prose(prose)) }
            }
        }
        return result
    }

    /// The answer without Markdown fences, for VoiceOver and copying.
    static func plainText(_ reply: String) -> String {
        segments(reply).map { segment in
            switch segment { case .prose(let text), .code(let text): text }
        }.joined(separator: "\n\n")
    }
}

private struct ReplyText: View {
    let reply: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(ReplyFormatting.segments(reply).enumerated()), id: \.offset) { _, segment in
                switch segment {
                case .prose(let text):
                    Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                         ?? AttributedString(text))
                        .textSelection(.enabled)
                case .code(let code):
                    Text(code)
                        .font(.system(size: 13, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
    }
}
