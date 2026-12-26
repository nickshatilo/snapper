import AppKit
import ServiceManagement
import SwiftUI

private enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case capture
    case overlay
    case history
    case shortcuts
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .capture: return "Capture"
        case .overlay: return "Overlay"
        case .history: return "History"
        case .shortcuts: return "Shortcuts"
        case .about: return "About"
        }
    }

    var iconName: String {
        switch self {
        case .general: return "gearshape"
        case .capture: return "camera"
        case .overlay: return "square.stack.3d.up"
        case .history: return "clock.arrow.circlepath"
        case .shortcuts: return "keyboard"
        case .about: return "info.circle"
        }
    }
}

struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(UpdateManager.self) private var updateManager
    @State private var selectedTab: SettingsTab = .general
    @State private var storageSize: String = "Calculating..."
    @State private var showClearHistoryConfirmation = false
    @State private var shortcutConflictMessage: String?

    var body: some View {
        @Bindable var appState = appState

        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().frame(width: 32, height: 32)
                    Text("Snapper").font(.title3.bold())
                }
                .padding(.leading, 6)
                .padding(.bottom, 16)

                ForEach(SettingsTab.allCases) { tab in
                    Button { selectedTab = tab } label: {
                        Label(tab.title, systemImage: tab.iconName)
                            .fontWeight(selectedTab == tab ? .semibold : .regular)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .frame(height: 34)
                    }
                    .buttonStyle(ToolButtonStyle(selected: selectedTab == tab))
                }
                Spacer()
                Text("Version \(appVersion)").font(.caption).foregroundStyle(.secondary).padding(.leading, 12)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 20)
            .frame(width: 164)
            .background(.bar)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(selectedTab.title).font(.title.bold())
                    switch selectedTab {
                    case .general:
                        systemSection(appState: $appState)
                        usageSection(appState: $appState)
                    case .capture:
                        captureOutputSection(appState: $appState)
                        captureBehaviorSection(appState: $appState)
                    case .overlay:
                        overlaySection(appState: $appState)
                    case .history:
                        historyStorageSection(appState: $appState)
                        historyRetentionSection(appState: $appState)
                        historyActionsSection
                    case .shortcuts:
                        shortcutsSection
                    case .about:
                        aboutSection
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            .id(selectedTab)
        }
        .frame(width: 740, height: 520)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            syncLaunchAtLoginState()
        }
        .onChange(of: selectedTab) { _, tab in
            if tab == .history {
                calculateStorageSize()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .historyDidChange)) { _ in
            if selectedTab == .history {
                calculateStorageSize()
            }
        }
    }

    private func systemSection(appState: Bindable<AppState>) -> some View {
        SettingsSection(title: "System") {
            ToggleRow(
                title: "Launch at Login",
                subtitle: "Automatically opens Snapper when your Mac starts.",
                isOn: launchAtLoginBinding(appState: appState)
            )

            ToggleRow(
                title: "Show Menu Bar Icon",
                subtitle: "Keep Snapper available from the menu bar at all times.",
                isOn: menuBarVisibilityBinding(appState: appState)
            )
        }
    }

    private func usageSection(appState: Bindable<AppState>) -> some View {
        SettingsSection(title: "Usage") {
            ToggleRow(
                title: "Play Capture Sound",
                subtitle: "Play a shutter sound after each successful capture.",
                isOn: appState.captureSound
            )

            if appState.captureSound.wrappedValue {
                RowWithTrailingControl(title: "Capture Sound") {
                    HStack(spacing: 8) {
                        Picker("Capture Sound", selection: appState.captureSoundName) {
                            ForEach(CaptureSound.allCases, id: \.self) { sound in
                                Text(sound.displayName).tag(sound)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 150)

                        Button("Preview") {
                            SoundPlayer.playCapture(appState.captureSoundName.wrappedValue)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }

            ToggleRow(
                title: "Copy to Clipboard",
                subtitle: "Immediately copy every capture image to the clipboard.",
                isOn: appState.copyToClipboard
            )

            ToggleRow(
                title: "Save to File",
                subtitle: "Automatically save every capture to your selected folder.",
                isOn: appState.saveToFile
            )
        }
    }

    private func captureOutputSection(appState: Bindable<AppState>) -> some View {
        SettingsSection(title: "Output") {
            RowWithTrailingControl(title: "Image Format") {
                Picker("Image Format", selection: appState.imageFormat) {
                    ForEach(ImageFormat.allCases, id: \.self) { format in
                        Text(format.displayName).tag(format)
                    }
                }
                .labelsHidden()
                .frame(width: 140)
            }

            if appState.imageFormat.wrappedValue.hasQuality {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 12) {
                        Text("\(appState.imageFormat.wrappedValue.displayName) Quality")
                        Spacer()
                        Slider(value: appState.jpegQuality, in: 0.1...1.0)
                            .frame(width: 180)
                        Text("\(Int(appState.jpegQuality.wrappedValue * 100))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 42, alignment: .trailing)
                    }
                    Text("Higher quality means larger files.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Filename Pattern")
                    .fontWeight(.medium)
                TextField("Snapper {date} at {time}", text: appState.filenamePattern)
                    .textFieldStyle(.roundedBorder)
                Text("Placeholders: {date}, {time}, {counter}, {app} and {type}.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Save Directory")
                    .fontWeight(.medium)
                HStack(spacing: 10) {
                    Text(appState.saveDirectory.wrappedValue.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Choose…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        if panel.runModal() == .OK, let url = panel.url {
                            appState.saveDirectory.wrappedValue = url
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private func captureBehaviorSection(appState: Bindable<AppState>) -> some View {
        SettingsSection(title: "Behavior") {
            ToggleRow(
                title: "Show Magnifier",
                subtitle: "Zoom near the cursor for pixel-level area selection.",
                isOn: appState.showMagnifier
            )

            ToggleRow(
                title: "Freeze Screen During Selection",
                subtitle: "Capture from a frozen frame instead of a live desktop.",
                isOn: appState.freezeScreen
            )

            ToggleRow(
                title: "Retina 2x Captures",
                subtitle: "Save captures at native Retina resolution.",
                isOn: appState.retina2x
            )

            ToggleRow(
                title: "Include Window Shadows",
                subtitle: "Keep drop shadows when capturing windows.",
                isOn: appState.windowCaptureIncludeShadow
            )

            ToggleRow(
                title: "All Displays in One Picture",
                subtitle: "Off, a full screen capture shows only the display your pointer is on.",
                isOn: appState.captureAllDisplays
            )

            ToggleRow(
                title: "Include the Cursor",
                subtitle: "Show the pointer in full screen, area and window captures.",
                isOn: appState.includeCursor
            )
        }
    }

    private func overlaySection(appState: Bindable<AppState>) -> some View {
        SettingsSection(title: "Quick Preview") {
            RowWithTrailingControl(title: "Screen Corner") {
                Picker("Screen Corner", selection: appState.overlayCorner) {
                    ForEach(OverlayCorner.allCases, id: \.self) { corner in
                        Text(corner.displayName).tag(corner)
                    }
                }
                .labelsHidden()
                .frame(width: 170)
            }

            RowWithTrailingControl(title: "Close Thumbnails") {
                Picker("Close Thumbnails", selection: appState.thumbnailAutoCloseSeconds) {
                    Text("Never").tag(0)
                    Text("After 5 seconds").tag(5)
                    Text("After 10 seconds").tag(10)
                    Text("After 30 seconds").tag(30)
                }
                .labelsHidden()
                .frame(width: 170)
            }

            Text(appState.thumbnailAutoCloseSeconds.wrappedValue == 0
                ? "Preview thumbnails stay visible until you dismiss them."
                : "They wait while you use them. A capture that isn’t saved anywhere else always stays.")
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    Text("Pinned Opacity")
                    Spacer()
                    Slider(value: appState.defaultPinnedOpacity, in: 0.1...1.0)
                        .frame(width: 180)
                    Text("\(Int(appState.defaultPinnedOpacity.wrappedValue * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 42, alignment: .trailing)
                }
                Text("Sets the starting opacity for newly pinned screenshots.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func historyStorageSection(appState: Bindable<AppState>) -> some View {
        SettingsSection(title: "Storage") {
            RowWithTrailingControl(title: "Location") {
                Text(Constants.App.historyDirectory.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            RowWithTrailingControl(title: "History Data") {
                Text(storageSize)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func historyRetentionSection(appState: Bindable<AppState>) -> some View {
        SettingsSection(title: "Retention") {
            RowWithTrailingControl(title: "Keep History For") {
                Picker("Keep history for", selection: appState.historyRetentionDays) {
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                    Text("90 days").tag(90)
                    Text("1 year").tag(365)
                    Text("Forever").tag(0)
                }
                .labelsHidden()
                .frame(width: 140)
                .onChange(of: appState.historyRetentionDays.wrappedValue) { _, days in
                    NotificationCenter.default.post(name: .historyRetentionChanged, object: days)
                }
            }
        }
    }

    private var historyActionsSection: some View {
        SettingsSection(title: "Actions", drawsDivider: false) {
            Button("Clear All History", role: .destructive) {
                showClearHistoryConfirmation = true
            }
            .buttonStyle(.bordered)
            .confirmationDialog("Clear all capture history?", isPresented: $showClearHistoryConfirmation) {
                Button("Clear All", role: .destructive) {
                    clearHistory()
                }
            }
        }
    }

    private var shortcutsSection: some View {
        SettingsSection(title: "Capture Shortcuts", drawsDivider: false) {
            ForEach(HotkeyAction.allCases, id: \.self) { action in
                RowWithTrailingControl(title: action.displayName) {
                    HStack(spacing: 6) {
                        HotkeyRecorder(binding: appState.hotkeyBindings[action]) { newBinding in
                            assignShortcut(newBinding, to: action)
                        }
                        .frame(width: 160, height: 24)

                        Button {
                            appState.hotkeyBindings[action] = nil
                            shortcutConflictMessage = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .disabled(appState.hotkeyBindings[action] == nil)
                        .help("Remove shortcut")
                    }
                }
            }

            if let shortcutConflictMessage {
                Text(shortcutConflictMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            Button("Reset to Defaults") {
                appState.hotkeyBindings = HotkeyBinding.defaultBindings
                shortcutConflictMessage = nil
            }
            .buttonStyle(.bordered)
        }
    }

    private func assignShortcut(_ binding: HotkeyBinding, to action: HotkeyAction) {
        if let conflict = appState.hotkeyBindings.first(where: { $0.value == binding && $0.key != action }) {
            shortcutConflictMessage = "\(binding.displayString) is already assigned to \(conflict.key.displayName)."
            return
        }
        shortcutConflictMessage = nil
        appState.hotkeyBindings[action] = binding
    }

    private var aboutSection: some View {
        SettingsSection(title: "Application", drawsDivider: false) {
            HStack(alignment: .center, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 48, height: 48)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Snapper")
                        .font(.headline)
                    Text("Version \(appVersion)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Check for Updates…", action: updateManager.checkForUpdates)
                    .buttonStyle(.borderedProminent)
                    .disabled(!updateManager.canCheckForUpdates)
            }

            HStack(spacing: 6) {
                Link("Made by Nick Shatilo", destination: URL(string: "https://nickshatilo.com")!)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let githubURL = URL(string: Constants.App.githubURL) {
                    Link("GitHub", destination: githubURL)
                        .font(.caption)
                }
            }

            ToggleRow(
                title: "Automatically Check for Updates",
                subtitle: "Periodically look for new signed Snapper releases.",
                isOn: Binding(
                    get: { updateManager.automaticallyChecksForUpdates },
                    set: updateManager.setAutomaticallyChecksForUpdates
                )
            )

            ToggleRow(
                title: "Automatically Download Updates",
                subtitle: "Download verified updates in the background and ask before relaunching.",
                isOn: Binding(
                    get: { updateManager.automaticallyDownloadsUpdates },
                    set: updateManager.setAutomaticallyDownloadsUpdates
                )
            )
            .disabled(!updateManager.allowsAutomaticUpdates)
        }
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    private func launchAtLoginBinding(appState: Bindable<AppState>) -> Binding<Bool> {
        Binding(
            get: { appState.launchAtLogin.wrappedValue },
            set: { enabled in
                setLaunchAtLogin(enabled)
            }
        )
    }

    private func menuBarVisibilityBinding(appState: Bindable<AppState>) -> Binding<Bool> {
        Binding(
            get: { appState.menuBarVisible.wrappedValue },
            set: { isVisible in
                appState.menuBarVisible.wrappedValue = isVisible
                NotificationCenter.default.post(name: .menuBarVisibilityChanged, object: isVisible)
            }
        )
    }

    private func syncLaunchAtLoginState() {
        appState.launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            print("Failed to set launch at login: \(error)")
        }
        syncLaunchAtLoginState()
    }

    private func calculateStorageSize() {
        DispatchQueue.global(qos: .utility).async {
            let size = StorageSizeCalculator.directorySize(at: Constants.App.historyDirectory)
            let formatted = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
            DispatchQueue.main.async {
                storageSize = formatted
            }
        }
    }

    private func clearHistory() {
        NotificationCenter.default.post(name: .clearHistoryRequested, object: nil)
    }
}

private struct SettingsSection<Content: View>: View {
    let title: String
    var drawsDivider: Bool = true
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title.uppercased())
                .font(.caption)
                .foregroundStyle(.secondary)

            content
        }
        .padding(.bottom, 12)
        .overlay(alignment: .bottom) {
            if drawsDivider {
                Divider()
                    .allowsHitTesting(false)
            }
        }
    }
}

private struct ToggleRow: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool
    var onChange: ((Bool) -> Void)?

    init(
        title: String,
        subtitle: String,
        isOn: Binding<Bool>,
        onChange: ((Bool) -> Void)? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
        self.onChange = onChange
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .fontWeight(.medium)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .onChange(of: isOn) { _, newValue in
            onChange?(newValue)
        }
    }
}

private struct RowWithTrailingControl<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .fontWeight(.medium)
                .frame(width: 150, alignment: .leading)
            content
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
