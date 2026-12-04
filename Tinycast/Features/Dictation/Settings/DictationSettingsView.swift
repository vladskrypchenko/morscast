import AppKit
import AVFoundation
import SwiftUI

struct DictationSettingsView: View {
    @Environment(DictationCoordinator.self) private var coordinator
    @Environment(AppSettings.self) private var settings
    @AppStorage(SonioxTranscriber.enabledKey) private var usesSoniox = false
    @State private var microphones: [AVCaptureDevice] = []
    @State private var modelSize: Int64?
    @State private var microphoneAccess = Permissions.microphoneAccess()
    var body: some View {
        @Bindable var settings = settings
        return Form {
            Section {
                Toggle(isOn: enabledBinding) {
                    SettingsFeatureToggleLabel(
                        anchor: .dictationDictation, title: "Enable Dictation",
                        subtitle: "Transcribe speech with a model on your Mac or in the cloud.")
                }
                if microphoneAccess != .authorized {
                    HStack(alignment: .center, spacing: Theme.Spacing.lg) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .frame(width: SettingsListMetrics.iconSize)
                        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                            Text("Microphone access required")
                                .foregroundStyle(.orange)
                            Text("Needed to record your dictation.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: Theme.Spacing.lg)
                        Button(
                            microphoneAccess == .notDetermined
                                ? "Grant Access…" : "Open System Settings"
                        ) {
                            if microphoneAccess == .notDetermined {
                                Task {
                                    _ = await Permissions.requestMicrophoneAccess()
                                    microphoneAccess = Permissions.microphoneAccess()
                                }
                            } else {
                                Permissions.openMicrophoneSettings()
                            }
                        }
                    }
                }
            }
            .settingsAnchor(.dictationDictation)

            if settings.dictationEnabled {
                Section {
                    Picker(selection: $settings.dictationMode) {
                        ForEach(DictationMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    } label: {
                        SettingsRowTitle(.dictationCommands, "Shortcut behavior")
                    }
                    HStack {
                        SettingsRowTitle(.dictationCommands, "Shortcut")
                        Spacer()
                        ShortcutRecorder(action: .dictation)
                    }
                    if settings.dictationMode == .pushToTalk {
                        let issue = coordinator.holdShortcutIssue
                        Text(
                            issue
                                ?? String(
                                    localized: """
                                        Hold a key combination or a single modifier; release it to \
                                        transcribe. Double taps work in toggle mode.
                                        """)
                        )
                        .font(.caption)
                        .foregroundStyle(issue == nil ? Color.secondary : Color.orange)
                    }
                    Toggle(isOn: $settings.dictationPlaysSounds) {
                        SettingsRowTitle(.dictationCommands, "Play sounds")
                        Text("Play a sound when recording starts and stops.")
                    }
                } header: {
                    SettingsSectionHeader(.dictationCommands)
                }

                Section {
                    Picker(selection: choiceBinding) {
                        Section("On This Mac") {
                            ForEach(DictationModel.allCases.filter { !$0.streams }) { model in
                                Text(model.title).tag(Choice.local(model))
                            }
                        }
                        Section("Live on This Mac") {
                            ForEach(DictationModel.allCases.filter(\.streams)) { model in
                                Text(model.title).tag(Choice.local(model))
                            }
                        }
                        Section("Cloud") {
                            Text(verbatim: "Soniox").tag(Choice.soniox)
                        }
                    } label: {
                        SettingsRowTitle(.dictationModel, "Model")
                        Text(modelSubtitle)
                    }

                    let installed = coordinator.models.isInstalled(settings.dictationModel)
                    let downloading = coordinator.models.downloading == settings.dictationModel
                    if usesSoniox {
                        APIKeyRow.soniox
                    } else if downloading {
                        DownloadProgressView(models: coordinator.models)
                    } else {
                        LabeledContent {
                            if installed {
                                Button("Remove") { removeModel(settings.dictationModel) }
                                    .disabled(
                                        coordinator.models.transcribing || coordinator.models.removing != nil)
                            } else {
                                Button("Download") { downloadModel(settings.dictationModel) }
                                    .disabled(
                                        coordinator.models.downloading != nil
                                            || coordinator.models.removing == settings.dictationModel)
                            }
                        } label: {
                            Text(
                                installed
                                    ? LocalizedStringResource(
                                        "dictation-model-installed", defaultValue: "Installed")
                                    : "Not installed")
                            Text(modelDescription)
                        }
                    }
                    if !usesSoniox, settings.dictationModel.streams, installed {
                        Picker(selection: streamingLanguageBinding) {
                            Text(LocalizedStringResource("dictation-language-auto", defaultValue: "Auto"))
                                .tag("")
                            Divider()
                            ForEach(streamingLanguages, id: \.code) { language in
                                Text(language.name).tag(language.code)
                            }
                        } label: {
                            SettingsRowTitle(.dictationModel, "Language")
                            Text("Auto tries each language, which takes longer.")
                        }
                    }
                    if usesSoniox || (settings.dictationModel.isQwen && installed) {
                        Picker(selection: languageBinding) {
                            Text(LocalizedStringResource("dictation-language-auto", defaultValue: "Auto"))
                                .tag("")
                            Divider()
                            ForEach(DictationLanguage.allCases) { language in
                                Text(language.displayName(locale: .current)).tag(language.rawValue)
                            }
                        } label: {
                            SettingsRowTitle(.dictationModel, "Language")
                        }
                    }
                } header: {
                    SettingsSectionHeader(.dictationModel)
                }

                if !usesSoniox {
                    Section {
                        Picker(selection: $settings.dictationIdleRelease) {
                            ForEach(DictationIdleRelease.allCases) { option in
                                Text(option.title(locale: .current)).tag(option)
                            }
                        } label: {
                            SettingsRowTitle(.dictationMemory, "Release model from memory")
                        }
                    } header: {
                        SettingsSectionHeader(.dictationMemory)
                    } footer: {
                        Text("Releasing it when idle frees memory. The next dictation takes a moment longer.")
                    }
                }

                Section {
                    Picker(selection: microphoneBinding) {
                        Text(microphones.isEmpty ? "No microphone available" : "System default")
                            .tag("")
                        if !microphones.isEmpty { Divider() }
                        ForEach(microphones, id: \.uniqueID) { microphone in
                            Text(microphone.localizedName).tag(microphone.uniqueID)
                        }
                    } label: {
                        SettingsRowTitle(.dictationOutput, "Microphone")
                    }
                    Picker(selection: $settings.dictationDestination) {
                        ForEach(DictationDestination.allCases) { destination in
                            Text(destination.title).tag(destination)
                        }
                    } label: {
                        SettingsRowTitle(.dictationOutput, "When finished")
                    }
                    if !usesSoniox {
                        Toggle(isOn: $settings.dictationLiveInsertion) {
                            SettingsRowTitle(.dictationOutput, "Insert while recording")
                            Text("Paste each chunk as you speak, instead of only when finished.")
                        }
                    }
                    Toggle(isOn: $settings.dictationAdaptsCapitalization) {
                        SettingsRowTitle(.dictationOutput, "Adapt capitalization")
                        Text("Match the first letter to the text before the cursor.")
                    }
                } header: {
                    SettingsSectionHeader(.dictationOutput)
                } footer: {
                    Text(
                        "Press Return to finish dictating or Escape to cancel. Protected fields may refuse insertion."
                    )
                }

            }
        }
        .formStyle(.grouped)
        .settingsScrollTarget(.dictation)
        .onAppear {
            microphoneAccess = Permissions.microphoneAccess()
        }
        // Device discovery takes ~350 ms cold, so it never runs on the pane's first frame.
        .task(id: settings.dictationEnabled) {
            guard settings.dictationEnabled else { return }
            microphones = await DictationCapture.discoverMicrophones()
        }
        .task {
            for await _ in NotificationCenter.default.notifications(
                named: NSApplication.didBecomeActiveNotification)
            {
                microphoneAccess = Permissions.microphoneAccess()
                if settings.dictationEnabled { microphones = await DictationCapture.discoverMicrophones() }
            }
        }
        .task(id: settings.dictationEnabled ? settings.dictationModel : nil) {
            modelSize = nil
            guard settings.dictationEnabled else { return }
            coordinator.models.refreshInstalledModels()
            await refreshModelSize(settings.dictationModel)
        }
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { settings.dictationEnabled },
            set: { coordinator.setEnabled($0) })
    }

    private var microphoneBinding: Binding<String> {
        Binding(
            get: { settings.dictationMicrophone ?? "" },
            set: { settings.dictationMicrophone = $0.isEmpty ? nil : $0 })
    }

    private enum Choice: Hashable {
        case local(DictationModel)
        case soniox
    }

    private var choiceBinding: Binding<Choice> {
        Binding(
            get: { usesSoniox ? .soniox : .local(settings.dictationModel) },
            set: { choice in
                switch choice {
                case .local(let model):
                    usesSoniox = false
                    settings.dictationModel = model
                case .soniox:
                    usesSoniox = true
                }
            })
    }

    private var modelSubtitle: String {
        guard !usesSoniox else {
            return String(localized: "Sends your voice to Soniox and types words as you speak.")
        }
        return settings.dictationModel.summary + " · " + settings.dictationModel.coverage
    }

    private var languageBinding: Binding<String> {
        Binding(
            get: { settings.dictationLanguage ?? "" },
            set: {
                settings.dictationLanguage = $0.isEmpty ? nil : $0
            })
    }

    private var streamingLanguages: [(code: String, name: String)] {
        settings.dictationModel.languageCodes.compactMap { code in
            DictationModel.languageName(code, locale: .current).map { (code, $0) }
        }
    }

    /// A language another pack named reads as Auto here, and stays stored for that pack.
    private var streamingLanguageBinding: Binding<String> {
        Binding(
            get: {
                let code = settings.dictationStreamingLanguage ?? ""
                return streamingLanguages.contains { $0.code == code } ? code : ""
            },
            set: { settings.dictationStreamingLanguage = $0.isEmpty ? nil : $0 })
    }

    private var modelDescription: String {
        let approximate = Int64(settings.dictationModel.approximateInstalledMegabytes) * 1_000_000
        return modelSize.map {
            String(localized: "\(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)) on disk")
        } ?? String(localized: "About \(approximate.formatted(.byteCount(style: .file))) on disk")
    }

    private struct DownloadProgressView: View {
        let models: DictationModelStore

        var body: some View {
            let progress = models.downloadProgress
            VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                LabeledContent {
                    Button("Cancel") { models.cancelDownload() }
                } label: {
                    Text(title)
                }
                if let progress, progress.total > 0 {
                    ProgressView(value: Double(progress.received), total: Double(progress.total))
                        .tint(.accentColor)
                        .accessibilityLabel("Model download progress")
                    HStack {
                        let received = progress.received.formatted(.byteCount(style: .file))
                        let total = progress.total.formatted(.byteCount(style: .file))
                        Text("\(received) of \(total)")
                        Spacer()
                        Text(
                            Double(progress.received) / Double(progress.total),
                            format: .percent.precision(.fractionLength(0)))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .accessibilityLabel("Preparing model download")
                }
            }
        }

        private var title: String {
            guard let progress = models.downloadProgress else {
                return String(localized: "Preparing download…")
            }
            return progress.total > 0 && progress.received >= progress.total
                ? String(localized: "Finishing download…") : String(localized: "Downloading model…")
        }
    }

    private func refreshModelSize(_ model: DictationModel) async {
        let size = await coordinator.models.installedSize(model)
        if !Task.isCancelled, settings.dictationModel == model { modelSize = size }
    }

    private func downloadModel(_ model: DictationModel) {
        Task {
            await coordinator.downloadModel(model)
            await refreshModelSize(model)
        }
    }

    private func removeModel(_ model: DictationModel) {
        Task {
            await coordinator.removeModel(model)
            await refreshModelSize(model)
        }
    }
}
