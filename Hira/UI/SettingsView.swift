import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct HiraSettingsView: View {
    @Bindable var settings: HiraSettings
    let controller: AgentController
    @State var selectedTab = 0

    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let sections = [
        ("Preferences", [0, 6, 4]),
        ("Capabilities", [1, 2, 3]),
        ("Application", [5, 7, 8])
    ]
    private let pages = [
        ("General", "switch.2"), ("Actions", "checkmark.shield"), ("Files", "folder"),
        ("Control", "cursorarrow.motionlines"), ("Conversation", "bubble.left.and.text.bubble.right"),
        ("Privacy", "hand.raised"), ("Appearance", "circle.lefthalf.filled"),
        ("Advanced", "slider.horizontal.3"), ("About", "info.circle")
    ]

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(sections, id: \.0) { section in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(section.0).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                .padding(.horizontal, 10).padding(.bottom, 3)
                            ForEach(section.1, id: \.self) { index in
                                Button {
                                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { selectedTab = index }
                                } label: {
                                    HStack(spacing: 9) {
                                        Image(systemName: pages[index].1)
                                            .frame(width: 18)
                                            .foregroundStyle(selectedTab == index ? Color.hiraAccent : .secondary)
                                        Text(pages[index].0).fontWeight(selectedTab == index ? .semibold : .regular)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 10).frame(height: 31)
                                    .background {
                                        if selectedTab == index {
                                            RoundedRectangle(cornerRadius: 9).fill(Color.hiraAccent.opacity(0.16))
                                                .matchedGeometryEffect(id: "selection", in: selection)
                                        }
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                .accessibilityAddTraits(selectedTab == index ? .isSelected : [])
                            }
                        }
                    }
                }.padding(12)
            }
            .frame(width: 173)
            .background(.bar)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text(pages[selectedTab].0).font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.leading, 22).padding(.vertical, 15)
                Divider()
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .toggleStyle(GooeySwitchStyle())
        .tint(.hiraAccent)
        .frame(minWidth: 700, idealWidth: 780, minHeight: 490, idealHeight: 530)
    }

    @ViewBuilder private var detail: some View {
        switch selectedTab {
        case 0: GeneralSettingsView(settings: settings)
        case 1: ActionsSettingsView(settings: settings)
        case 2: FilesSettingsView(settings: settings, controller: controller)
        case 3: ControlSettingsView(settings: settings, controller: controller)
        case 4: ConversationSettingsView(settings: settings, controller: controller)
        case 5: PrivacySettingsView(settings: settings, controller: controller)
        case 6: AppearanceSettingsView(settings: settings)
        case 7: AdvancedSettingsView(settings: settings, controller: controller)
        default: AboutSettingsView()
        }
    }
}

private struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct GeneralSettingsView: View {
    @Bindable var settings: HiraSettings
    var body: some View {
        Form {
            SettingsSection(title: "Startup and presence") {
                Toggle("Launch Hira at login", isOn: $settings.launchAtLogin)
                Text(settings.launchAtLoginStatus).font(.caption).foregroundStyle(.secondary)
                Toggle("Show Hira in the menu bar", isOn: $settings.showInMenuBar)
                Toggle("Show Hira in the Dock", isOn: $settings.showInDock)
                if !settings.showInMenuBar && !settings.showInDock {
                    Text("With both off, open Hira with \(settings.globalShortcut.modifier.displayName).")
                        .font(.caption).foregroundStyle(.orange)
                }
                Text("Hira stays running in the menu bar when its windows close. Press the shortcut or click the menu-bar orb to ask something.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            SettingsSection(title: "Global Shortcut") {
                Picker("Shortcut", selection: $settings.globalShortcut.modifier) {
                    ForEach(GlobalShortcut.Modifier.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                HStack(spacing: 6) {
                    Circle().fill(GlobalShortcutManager.shared.isRegistered ? .green : .orange).frame(width: 7, height: 7)
                    Text(GlobalShortcutManager.shared.statusMessage).font(.caption).foregroundStyle(.secondary)
                }
            }
            SettingsSection(title: "After Completing a Task") {
                Picker("Behaviour", selection: $settings.completionBehaviour) {
                    ForEach(CompletionBehaviour.allCases, id: \.self) { behaviour in
                        Text(behaviour == .collapse ? "\(behaviour.title) — Recommended" : behaviour.title).tag(behaviour)
                    }
                }.pickerStyle(.radioGroup).labelsHidden()
                Text(settings.completionBehaviour.summary).font(.caption).foregroundStyle(.secondary)
                Text("Results always stay in History. Hira never hides while it needs your approval or an answer.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }
}

private struct ActionsSettingsView: View {
    @Bindable var settings: HiraSettings
    @State private var confirmIrreversible = false

    var body: some View {
        Form {
            SettingsSection(title: "Approval Mode") {
                Picker("Approval Mode", selection: $settings.approvalMode) {
                    ForEach(ApprovalMode.allCases, id: \.self) { mode in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mode == .smart ? "\(mode.title) — Recommended" : mode.title)
                            Text(mode.summary).font(.caption).foregroundStyle(.secondary)
                        }.tag(mode)
                    }
                }.pickerStyle(.radioGroup).labelsHidden()
            }
            if settings.approvalMode == .auto {
                SettingsSection(title: "Irreversible Actions") {
                    Toggle("Automatically perform irreversible or external actions", isOn: Binding(
                        get: { settings.autoIrreversibleActions },
                        set: { newValue in
                            if newValue { confirmIrreversible = true } else { settings.autoIrreversibleActions = false }
                        }))
                    Text("When off, Hira still pauses before sending, submitting, publishing, buying, paying, transferring, installing, or permanently deleting.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            SettingsSection(title: "Always Protected") {
                Text("In every mode, Hira never enters passwords, one-time codes, or payment details, never approves macOS security or privacy prompts, and never bypasses Touch ID, Keychain, or authentication dialogs.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            SettingsSection(title: "Working Inside Apps") {
                Stepper("Maximum actions per app task: \(settings.maximumTaskSteps)", value: $settings.maximumTaskSteps, in: 1...25)
                Text("How many clicks or text entries Hira may make inside an app for one request before it stops and reports back.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Let Hira perform irreversible actions without asking?", isPresented: $confirmIrreversible) {
            Button("Allow Irreversible Actions") { settings.autoIrreversibleActions = true }
            Button("Keep Asking", role: .cancel) {}
        } message: {
            Text("Hira will send, submit, publish, buy, or install when a task calls for it, without stopping to check. These can’t be undone. Credentials and macOS security prompts stay protected.")
        }
    }
}

private struct FilesSettingsView: View {
    @Bindable var settings: HiraSettings
    let controller: AgentController
    @State private var confirmClearRecovery = false
    var body: some View {
        Form {
            SettingsSection(title: "File Access") {
                Picker("File Access", selection: $settings.filesystemAccessMode) {
                    Text("Universal — Recommended").tag(FilesystemAccessMode.universal)
                    Text("Restricted Folders").tag(FilesystemAccessMode.restricted)
                }.pickerStyle(.radioGroup).labelsHidden()
                Text(settings.filesystemAccessMode == .universal
                     ? "Hira can work with files your macOS account can access."
                     : "Hira can only work inside folders you choose.")
                    .foregroundStyle(.secondary)
                Text("Protected system locations remain restricted.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if settings.filesystemAccessMode == .restricted {
                SettingsSection(title: "Allowed Folders") {
                    if controller.folders.authorisedFolders.isEmpty {
                        Text("No folders added").foregroundStyle(.secondary)
                    }
                    ForEach(controller.folders.authorisedFolders, id: \.self) { folder in
                        HStack {
                            Image(systemName: "folder.fill").foregroundStyle(.secondary)
                            Text(folder.path(percentEncoded: false)).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Remove", systemImage: "minus.circle") { controller.folders.removeFolder(folder) }
                                .labelStyle(.iconOnly).help("Remove folder")
                        }
                    }
                    Button("Add Folder…", systemImage: "plus") { Task { await controller.chooseFolder() } }
                }
            }
            SettingsSection(title: "When a File Already Exists") {
                Picker("Collision", selection: $settings.collisionPolicy) {
                    Text("Keep both — Recommended").tag(CollisionPolicy.keepBoth)
                    Text("Ask").tag(CollisionPolicy.ask)
                    Text("Skip").tag(CollisionPolicy.skip)
                    Text("Replace (the old one goes to Hira recovery)").tag(CollisionPolicy.replace)
                }.pickerStyle(.radioGroup).labelsHidden()
                Text("Hira never silently overwrites. Keep both names the new item like Finder does, e.g. “report 2.pdf”.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            SettingsSection(title: "Undo Recovery") {
                LabeledContent("Undo Recovery", value: ByteCountFormatter.string(
                    fromByteCount: controller.recoveryStore.recoverySize, countStyle: .file))
                Picker("Keep recoverable items for", selection: $settings.undoRecoveryRetention) {
                    ForEach(UndoRecoveryRetention.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .onChange(of: settings.undoRecoveryRetention) { _, _ in controller.cleanExpiredRecovery() }
                HStack {
                    Button("Clean Expired Items") { controller.cleanExpiredRecovery() }
                    Button("Clear All Undo Recovery…", role: .destructive) { confirmClearRecovery = true }
                }
                if controller.recoveryStore.suspiciousCount > 0 {
                    Text("\(controller.recoveryStore.suspiciousCount) item(s) need manual review and were not removed.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }.formStyle(.grouped)
        .confirmationDialog("Clear all Undo recovery?", isPresented: $confirmClearRecovery) {
            Button("Clear Undo Recovery", role: .destructive) { controller.clearAllUndoRecovery() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will make some previous file actions impossible to undo. History entries will remain and show Undo Expired.")
        }
    }
}

private struct ControlSettingsView: View {
    @Bindable var settings: HiraSettings
    let controller: AgentController
    var body: some View {
        Form {
            SettingsSection(title: "Permissions") {
                permissionRow("Accessibility", ready: controller.control.accessibilityGranted) {
                    controller.control.requestAccessibility()
                }
                permissionRow("Visual Control", ready: controller.control.visualControlReady) {
                    controller.control.requestVisualControl()
                }
            }
            SettingsSection(title: "Control") {
                Toggle("Allow semantic app control", isOn: $settings.semanticControlEnabled)
                Toggle("Allow screenshot-based visual fallback", isOn: $settings.visualFallbackEnabled)
                Text("Hira always uses Accessibility first; the visual fallback is only tried when Accessibility can’t reach a control, and captures are never saved.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }

    private func permissionRow(_ name: String, ready: Bool, enable: @escaping () -> Void) -> some View {
        HStack {
            Text(name)
            Spacer()
            Text(ready ? "Ready" : "Not Granted").foregroundStyle(ready ? .green : .secondary)
            if !ready { Button("Enable", action: enable) }
            Button("Open System Settings") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy")!)
            }
        }
    }
}

private struct ConversationSettingsView: View {
    private let library = LocalModelLibrary.shared
    @State private var downloadError: String?
    @State private var confirmDelete = false
    @State private var memoryError: String?
    @Bindable var settings: HiraSettings
    let controller: AgentController
    var body: some View {
        Form {
            SettingsSection(title: "Chat model") {
                Picker("Provider", selection: $settings.chatProvider) {
                    ForEach(ChatProvider.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.disabled(library.downloading != nil)
                .onChange(of: settings.chatProvider) { controller.refreshAvailability() }
                .onChange(of: settings.localModel) { controller.refreshAvailability() }
                .onChange(of: library.installed) { controller.refreshAvailability() }
                if settings.chatProvider == .local {
                    Picker("Model", selection: $settings.localModel) {
                        ForEach(LocalChatModel.allCases.filter { LocalChatModel.choices().contains($0) || library.installed.contains($0) }, id: \.self) { model in
                            Text(model.displayName + " · " + model.downloadSize + (model == .recommended ? " · Recommended" : "")).tag(model)
                        }
                    }.disabled(library.downloading != nil)
                    .onChange(of: settings.localModel) { downloadError = nil }
                    if let current = library.downloading {
                        ProgressView(value: library.fraction)
                        HStack {
                            Text(library.status).font(.caption)
                            Spacer()
                            Button("Cancel") { library.cancel() }
                                .accessibilityLabel("Cancel download of " + current.displayName)
                        }
                    } else if library.installed.contains(settings.localModel) {
                        HStack {
                            Label("Ready for offline chat", systemImage: "checkmark.circle")
                            Spacer()
                            Button("Delete…", role: .destructive) { confirmDelete = true }
                                .disabled(library.generating == settings.localModel)
                        }
                        .confirmationDialog("Delete " + settings.localModel.displayName + " from this Mac?", isPresented: $confirmDelete) {
                            Button("Delete model", role: .destructive) {
                                do { try library.delete(settings.localModel); downloadError = nil }
                                catch { downloadError = error.localizedDescription }
                            }
                        }
                    } else {
                        Button("Download") {
                            let model = settings.localModel
                            downloadError = nil
                            Task {
                                do { try await library.install(model) }
                                catch is CancellationError {}
                                catch let error as URLError where error.code == .cancelled {}
                                catch { downloadError = error.localizedDescription }
                            }
                        }
                        Text("Once downloaded, this model runs directly in Hira on your Mac.").font(.caption)
                    }
                    if let downloadError { Text(downloadError).font(.caption) }
                } else if settings.chatProvider != .apple {
                    Text("Chat requests, relevant history, saved facts and requested document text go to the selected CLI using its existing sign-in.")
                    Text(settings.chatProvider.executable?.path ?? "Install and sign in to the CLI first.").font(.caption)
                }
                Text("Hira handles Mac commands. Multi-step planning and visual control use Apple Intelligence.").font(.caption)
            }
            SettingsSection(title: "Conversation") {
                Toggle("Remember recent context for follow-ups", isOn: $settings.conversationContextEnabled)
                Text("Reopen the panel within five seconds to resume the chat. After that the transcript clears. When context is enabled, Hira can still use your name and recent file and app references until you quit.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Forget Current Conversation") {
                    controller.dismissResult()
                    controller.conversation.reset()
                }.disabled(controller.isRunning)
            }
            SettingsSection(title: "Saved Memory") {
                Text("Say “remember that” followed by a fact to save it on this Mac across chats.")
                ForEach(controller.conversation.memories, id: \.self) { fact in
                    HStack {
                        Text(fact)
                        Spacer()
                        Button("Forget") {
                            do { try controller.conversation.replaceMemories(controller.conversation.memories.filter { $0 != fact }) }
                            catch { memoryError = error.localizedDescription }
                        }
                    }
                }
                if let memoryError { Text(memoryError) }
            }
            SettingsSection(title: "Conversation History") {
                Toggle("Store conversation history", isOn: $settings.storeConversationHistory)
                Text("Off by default. When on, recent exchanges appear in History; sensitive text is redacted.")
                    .font(.caption).foregroundStyle(.secondary)
            }

        }.formStyle(.grouped)
    }
}

private struct PrivacySettingsView: View {
    @Bindable var settings: HiraSettings
    let controller: AgentController
    @State private var confirmClear = false
    var body: some View {
        Form {
            SettingsSection(title: "Task History") {
                Toggle("Store task history", isOn: $settings.historyEnabled)
                Toggle("Store concise action summaries", isOn: $settings.actionSummariesEnabled)
                Button("Clear History…", role: .destructive) { confirmClear = true }
            }
            SettingsSection(title: "Temporary Data") {
                Text("Visual captures are task-scoped and deleted after use. Hira has no analytics or telemetry.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Clear Hira’s history?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) {
                controller.taskOrchestrator.clearHistory()
                controller.conversation.clearStoredHistory()
            }
        } message: {
            Text("Task and conversation entries are removed. Undo transactions and required recovery data are retained independently for safety.")
        }
    }
}

private struct AppearanceSettingsView: View {
    @Bindable var settings: HiraSettings
    var body: some View {
        Form {
            SettingsSection(title: "Theme") {
                Picker("Theme", selection: $settings.appearance) {
                    Text("System").tag(HiraAppearance.system)
                    Text("Light").tag(HiraAppearance.light)
                    Text("Dark").tag(HiraAppearance.dark)
                }.pickerStyle(.segmented)
            }
            SettingsSection(title: "Command window") {
                LabeledContent("Background transparency", value: settings.panelTransparency.formatted(.percent))
                Slider(value: $settings.panelTransparency, in: 0...0.85, step: 0.05)
                    .accessibilityLabel("Background transparency")
            }
        }.formStyle(.grouped)
    }
}

private struct AdvancedSettingsView: View {
    @Bindable var settings: HiraSettings
    let controller: AgentController
    var body: some View {
        Form {
            SettingsSection(title: "Diagnostics") {
                Text("Hira Storage").font(.headline)
                LabeledContent("History", value: ByteCountFormatter.string(
                    fromByteCount: controller.store?.storageSize ?? 0, countStyle: .file))
                LabeledContent("Undo Recovery", value: ByteCountFormatter.string(
                    fromByteCount: controller.recoveryStore.recoverySize, countStyle: .file))
                LabeledContent("Temporary Data", value: ByteCountFormatter.string(
                    fromByteCount: LocalControlConfiguration.temporaryDataSize(), countStyle: .file))
                Toggle("Show detailed task progress", isOn: $settings.detailedProgress)
                Button("Export Support Report…") { exportSupportReport() }
                Button("Open Local Logs") {
                    NSWorkspace.shared.open(FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent("Logs", isDirectory: true))
                }
                #if DEBUG
                Text("Developer diagnostics are enabled in this Debug build.")
                    .font(.caption).foregroundStyle(.secondary)
                #endif
            }
        }.formStyle(.grouped)
    }

    /// Non-sensitive: version, settings choices, permission state, and recent timings. No prompts,
    /// file names, or conversation text.
    private func exportSupportReport() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Hira Support Report.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let info = Bundle.main.infoDictionary ?? [:]
        var lines = [
            "Hira \(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?"))",
            "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Approval mode: \(settings.approvalMode.rawValue); auto irreversible: \(settings.autoIrreversibleActions)",
            "File access: \(settings.filesystemAccessMode.rawValue); collision: \(settings.collisionPolicy.rawValue)",
            "Menu bar: \(settings.showInMenuBar); Dock: \(settings.showInDock); launch at login: \(settings.launchAtLogin)",
            "After completing a task: \(settings.completionBehaviour.rawValue); appearance: \(settings.appearance.rawValue)",
            "Model: \(controller.modelStatus)",
            "Accessibility: \(controller.control.accessibilityGranted); Visual Control: \(controller.control.visualControlReady)",
            "", "Recent timings (ms):"
        ]
        lines += PerformanceMonitor.shared.recent.suffix(60).map {
            "\($0.category.rawValue) \($0.operation): \(Int($0.duration * 1000)) \($0.outcome)"
        }
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}

private struct AboutSettingsView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 96, height: 96)
            Text("Hira").font(.title.bold())
            Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.8.0") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "22"))")
            Text("Local-first AI assistant for macOS.").foregroundStyle(.secondary)
            Text("On-device reasoning. Typed, policy-governed capabilities. macOS privacy protections always apply.")
                .multilineTextAlignment(.center).font(.callout).foregroundStyle(.secondary).frame(maxWidth: 420)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
