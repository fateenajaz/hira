import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct HiraSettingsView: View {
    @Bindable var settings: HiraSettings
    let controller: AgentController
    @State var selectedTab = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            GeneralSettingsView(settings: settings)
                .tabItem { Label("General", systemImage: "gear") }
                .tag(0)
            ActionsSettingsView(settings: settings)
                .tabItem { Label("Actions", systemImage: "checkmark.shield") }
                .tag(1)
            FilesSettingsView(settings: settings, controller: controller)
                .tabItem { Label("Files", systemImage: "folder") }
                .tag(2)
            ControlSettingsView(settings: settings, controller: controller)
                .tabItem { Label("Control", systemImage: "cursorarrow.motionlines") }
                .tag(3)
            ConversationSettingsView(settings: settings, controller: controller)
                .tabItem { Label("Conversation", systemImage: "bubble.left.and.text.bubble.right") }
                .tag(4)
            PrivacySettingsView(settings: settings, controller: controller)
                .tabItem { Label("Privacy", systemImage: "hand.raised") }
                .tag(5)
            AppearanceSettingsView(settings: settings)
                .tabItem { Label("Appearance", systemImage: "paintbrush") }
                .tag(6)
            AdvancedSettingsView(settings: settings, controller: controller)
                .tabItem { Label("Advanced", systemImage: "wrench.and.screwdriver") }
                .tag(7)
            AboutSettingsView()
                .tabItem { Label("About", systemImage: "info.circle") }
                .tag(8)
        }
        .frame(width: 740, height: 500)
        .padding(16)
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
            SettingsSection(title: "General") {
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
    @State private var download: Task<Void, Never>?
    @State private var downloadStatus = ""
    @State private var installed = false
    @State private var memoryError: String?
    @Bindable var settings: HiraSettings
    let controller: AgentController
    var body: some View {
        Form {
            SettingsSection(title: "Chat model") {
                Picker("Provider", selection: $settings.chatProvider) {
                    ForEach(ChatProvider.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.disabled(download != nil)
                .onChange(of: settings.chatProvider) { controller.refreshAvailability() }
                if settings.chatProvider == .local {
                    Picker("Model", selection: $settings.localModel) {
                        ForEach(LocalChatModel.choices(), id: \.self) { model in
                            Text(model.rawValue + " · " + model.downloadSize + (model == .recommended ? " · Recommended" : "")).tag(model)
                        }
                    }.disabled(download != nil)
                    .task(id: settings.localModel) {
                        installed = false
                        downloadStatus = ""
                        let model = settings.localModel
                        do {
                            let available = try await OllamaClient.isInstalled(model)
                            guard !Task.isCancelled, download == nil else { return }
                            installed = available
                            if available { downloadStatus = "Ready · " + model.rawValue }
                        } catch {
                            if !Task.isCancelled, download == nil { downloadStatus = "Start Ollama to use local models." }
                        }
                    }
                    Text("The recommendation uses this Mac’s unified memory. Install and start Ollama, then download a model. Chats run locally.")
                    HStack {
                        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.electron.ollama") {
                            Button("Open Ollama") { NSWorkspace.shared.open(url) }
                        } else {
                            Link("Get Ollama", destination: URL(string: "https://ollama.com/download/mac")!)
                        }
                        if download == nil {
                            Button("Download model") {
                                let model = settings.localModel
                                downloadStatus = "Connecting to Ollama…"
                                download = Task {
                                    defer { download = nil }
                                    do {
                                        try await OllamaClient.download(model) { downloadStatus = $0 }
                                        installed = true
                                    }
                                    catch { downloadStatus = Task.isCancelled ? "Download cancelled." : "Start Ollama and retry. " + error.localizedDescription }
                                }
                            }.disabled(installed)
                        } else { Button("Cancel download") { download?.cancel() } }
                    }
                    if !downloadStatus.isEmpty { Text(downloadStatus).font(.caption) }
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
            Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.6.1") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "20"))")
            Text("Local-first AI assistant for macOS.").foregroundStyle(.secondary)
            Text("On-device reasoning. Typed, policy-governed capabilities. macOS privacy protections always apply.")
                .multilineTextAlignment(.center).font(.callout).foregroundStyle(.secondary).frame(maxWidth: 420)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
