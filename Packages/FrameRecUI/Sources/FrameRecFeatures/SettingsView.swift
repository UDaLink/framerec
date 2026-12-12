import SwiftUI
import AppKit
import FrameRecCore
import FrameRecSystem
import FrameRecDesignSystem

public struct SettingsView: View {
    @Bindable private var model: SettingsModel
    private let permissions: PermissionService

    public init(model: SettingsModel, permissions: PermissionService = SystemPermissionService()) {
        self.model = model
        self.permissions = permissions
    }

    public var body: some View {
        TabView {
            GeneralSettingsView(model: model)
                .tabItem { Label("General", systemImage: "gearshape") }
            VideoSettingsView(model: model)
                .tabItem { Label("Video", systemImage: "film") }
            AudioSettingsView(model: model)
                .tabItem { Label("Audio", systemImage: "waveform") }
            CursorSettingsView(model: model)
                .tabItem { Label("Cursor", systemImage: "cursorarrow") }
            CameraSettingsView(model: model)
                .tabItem { Label("Camera", systemImage: "camera") }
            ShortcutSettingsView(model: model)
                .tabItem { Label("Shortcuts", systemImage: "command") }
            AboutSettingsView()
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 560, height: 560)
        .padding(.top, 8)
    }
}

// MARK: - General

private struct GeneralSettingsView: View {
    @Bindable var model: SettingsModel

    private var presets: [RecordingPreset] { RecordingPreset.allCases }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                SettingsSection(
                    "Preset",
                    subtitle: "Presets only change defaults; every value below stays editable."
                ) {
                    SettingRow("Profile") {
                        Picker("", selection: Binding(
                            get: { model.settings.preset },
                            set: { model.apply(preset: $0) }
                        )) {
                            ForEach(presets) { preset in
                                Text(LocalizedStringKey(preset.displayName)).tag(preset)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 320)
                    }
                }

                SettingsSection("Recording") {
                    SettingRow("Countdown", help: "Gives you time to arrange windows before the first frame.") {
                        Picker("", selection: $model.settings.countdownSeconds) {
                            Text("Off").tag(0)
                            Text("3 s").tag(3)
                            Text("5 s").tag(5)
                            Text("10 s").tag(10)
                        }
                        .labelsHidden()
                        .frame(width: 110)
                    }
                    RowDivider()
                    SettingRow("Show floating HUD", help: "Timer, bitrate and dropped frames while recording. The HUD is excluded from the capture.") {
                        Toggle("", isOn: $model.settings.showsHUD).labelsHidden()
                    }
                    RowDivider()
                    SettingRow("Sound feedback", help: "A short cue when recording starts and stops.") {
                        Toggle("", isOn: $model.settings.playsFeedbackSounds).labelsHidden()
                    }
                    RowDivider()
                    SettingRow("Launch at login") {
                        Toggle("", isOn: Binding(
                            get: { model.settings.launchAtLogin },
                            set: { newValue in
                                model.settings.launchAtLogin = newValue
                                LaunchAtLogin.setEnabled(newValue)
                            }
                        ))
                        .labelsHidden()
                    }
                }

                SettingsSection("Storage") {
                    SettingRow("Recordings folder", help: (model.settings.recordingsDirectory.path as NSString).abbreviatingWithTildeInPath) {
                        Button("Choose…") { chooseDirectory() }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                    RowDivider()
                    SettingRow("Library", help: String(format: NSLocalizedString("%d recordings, %@", comment: ""), model.recordingCount, ByteFormatting.string(model.recordingBytes))) {
                        Button("Reveal") {
                            NSWorkspace.shared.open(model.settings.recordingsDirectory)
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    }
                }
            }
            .padding(Theme.Spacing.l)
        }
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = model.settings.recordingsDirectory
        if panel.runModal() == .OK, let url = panel.url {
            model.settings.recordingsDirectory = url
            model.refreshLibraryStats()
        }
    }
}

// MARK: - Video

private struct VideoSettingsView: View {
    @Bindable var model: SettingsModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                SettingsSection("Codec") {
                    SettingRow(
                        "Codec",
                        help: "H.264 plays everywhere. HEVC is about a third smaller but not every browser or chat client accepts it."
                    ) {
                        Picker("", selection: $model.settings.video.codec) {
                            ForEach(VideoCodec.allCases) { codec in
                                Text(LocalizedStringKey(codec.displayName)).tag(codec)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 200)
                    }
                    RowDivider()
                    SettingRow("Frame rate") {
                        Picker("", selection: $model.settings.video.frameRate) {
                            Text("30 fps").tag(FrameRate.fps30)
                            Text("60 fps").tag(FrameRate.fps60)
                            Text("120 fps").tag(FrameRate.fps120)
                        }
                        .labelsHidden()
                        .frame(width: 140)
                    }
                    RowDivider()
                    SettingRow("Quality", help: "Measured at 1080p60: Light 8 Mbps, Standard 16 Mbps, High 32 Mbps. Scales with resolution.") {
                        Picker("", selection: $model.settings.video.bitratePreset) {
                            ForEach(BitratePreset.allCases) { preset in
                                Text(LocalizedStringKey(preset.displayName)).tag(preset)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 260)
                    }
                    RowDivider()
                    SettingRow("Resolution cap") {
                        Picker("", selection: $model.settings.video.resolutionPolicy) {
                            ForEach(ResolutionPolicy.allCases) { policy in
                                Text(LocalizedStringKey(policy.displayName)).tag(policy)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 180)
                    }
                }

                SettingsSection("Pointer") {
                    SettingRow(
                        "Burn the pointer into the pixels",
                        help: "Off by default: the pointer is recorded as data so it can be restyled, and so the video stays stable frame to frame."
                    ) {
                        Toggle("", isOn: $model.settings.video.burnsCursorIntoPixels).labelsHidden()
                    }
                }
            }
            .padding(Theme.Spacing.l)
        }
    }
}

// MARK: - Audio

private struct AudioSettingsView: View {
    @Bindable var model: SettingsModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                SettingsSection(
                    "Tracks",
                    subtitle: "System audio and microphone are written as two separate tracks, so you can rebalance them later without a remix."
                ) {
                    SettingRow("Record system audio") {
                        Toggle("", isOn: $model.settings.audio.capturesSystemAudio).labelsHidden()
                    }
                    RowDivider()
                    SettingRow("Record microphone") {
                        Toggle("", isOn: $model.settings.audio.capturesMicrophone).labelsHidden()
                    }
                }

                SettingsSection("Microphone") {
                    SettingRow("Input device") {
                        Picker("", selection: Binding(
                            get: { model.settings.preferredMicrophoneUID ?? "" },
                            set: { model.settings.preferredMicrophoneUID = $0.isEmpty ? nil : $0 }
                        )) {
                            ForEach(model.microphones) { device in
                                Text(device.name).tag(device.id)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 240)
                    }
                    RowDivider()
                    SettingRow(
                        "Voice processing",
                        help: "Echo cancellation, automatic gain and noise suppression in one switch. Great for narration, wrong for music — it removes high frequencies and forces mono."
                    ) {
                        Toggle("", isOn: $model.settings.audio.voiceProcessingEnabled).labelsHidden()
                    }
                    RowDivider()
                    Text("Echo cancellation only engages when the microphone and the speakers are the same device. With headphones it does nothing.")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                }
            }
            .padding(Theme.Spacing.l)
        }
    }
}

// MARK: - Cursor

private struct CursorSettingsView: View {
    @Bindable var model: SettingsModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                SettingsSection("Cursor track") {
                    SettingRow("Record pointer as data", help: "Stores position and clicks as a sidecar file. Required for the composed output and for click highlights.") {
                        Toggle("", isOn: $model.settings.cursor.recordsCursorTrack).labelsHidden()
                    }
                    RowDivider()
                    SettingRow("Highlight clicks") {
                        Toggle("", isOn: $model.settings.cursor.highlightsClicks).labelsHidden()
                    }
                    RowDivider()
                    SettingRow("Pointer size") {
                        Slider(value: $model.settings.cursor.cursorScale, in: 0.8...2.0, step: 0.05)
                            .frame(width: 180)
                        Text(String(format: "%.2f×", model.settings.cursor.cursorScale))
                            .font(Theme.Typography.mono)
                            .foregroundStyle(Theme.secondaryText)
                            .frame(width: 46, alignment: .trailing)
                    }
                }

                SettingsSection("Output") {
                    SettingRow("Compose after recording", help: "Burns the cursor and click highlights into a share-ready file right after you stop. The raw capture is kept.") {
                        Toggle("", isOn: $model.settings.output.autoComposesCursorTrack).labelsHidden()
                    }
                    RowDivider()
                    SettingRow("Keep the raw capture", help: "Moves the cursor-free original into a raw/ subfolder once the composed file exists.") {
                        Toggle("", isOn: $model.settings.output.keepsRawCopy).labelsHidden()
                    }
                }
            }
            .padding(Theme.Spacing.l)
        }
    }
}

// MARK: - Camera

private struct CameraSettingsView: View {
    @Bindable var model: SettingsModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                SettingsSection(
                    "Camera bubble",
                    subtitle: "Recorded to its own file and composited afterwards, so turning the bubble off later costs nothing."
                ) {
                    SettingRow("Record camera") {
                        Toggle("", isOn: $model.settings.camera.enabled).labelsHidden()
                    }
                    RowDivider()
                    SettingRow("Device") {
                        Picker("", selection: Binding(
                            get: { model.settings.preferredCameraUID ?? "" },
                            set: { model.settings.preferredCameraUID = $0.isEmpty ? nil : $0 }
                        )) {
                            ForEach(model.cameras) { device in
                                Text(device.name).tag(device.id)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 240)
                    }
                    RowDivider()
                    SettingRow("Bubble size") {
                        Slider(value: $model.settings.camera.sizeRatio, in: 0.1...0.32, step: 0.01)
                            .frame(width: 180)
                        Text("\(Int(model.settings.camera.sizeRatio * 100))%")
                            .font(Theme.Typography.mono)
                            .foregroundStyle(Theme.secondaryText)
                            .frame(width: 46, alignment: .trailing)
                    }
                    RowDivider()
                    SettingRow("Margin") {
                        Slider(value: $model.settings.camera.marginRatio, in: 0.01...0.08, step: 0.005)
                            .frame(width: 180)
                        Text("\(Int(model.settings.camera.marginRatio * 100))%")
                            .font(Theme.Typography.mono)
                            .foregroundStyle(Theme.secondaryText)
                            .frame(width: 46, alignment: .trailing)
                    }
                }

                SettingsSection("Privacy") {
                    Text("Camera footage never leaves this Mac. Nothing is uploaded, ever.")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .padding(Theme.Spacing.l)
        }
    }
}

// MARK: - Shortcuts

private struct ShortcutSettingsView: View {
    @Bindable var model: SettingsModel
    @State private var status: [HotKeyAction: String] = [:]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.l) {
                SettingsSection(
                    "Global shortcuts",
                    subtitle: "These work from any app and need no Accessibility permission."
                ) {
                    SettingRow("Enable shortcuts") {
                        Toggle("", isOn: $model.settings.hotKeys.enabled).labelsHidden()
                    }
                    RowDivider()
                    shortcutRow(.recordToggle, spec: $model.settings.hotKeys.recordToggle)
                    RowDivider()
                    shortcutRow(.pauseResume, spec: $model.settings.hotKeys.pauseResume)
                    RowDivider()
                    shortcutRow(.cancelRecording, spec: $model.settings.hotKeys.cancelRecording)
                    RowDivider()
                    shortcutRow(.regionCapture, spec: $model.settings.hotKeys.regionCapture)
                }

                HStack {
                    Text("Shortcuts are applied the next time the app launches.")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.tertiaryText)
                    Spacer()
                    Button("Restore defaults") {
                        model.settings.hotKeys = HotKeyBindings()
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
            }
            .padding(Theme.Spacing.l)
        }
    }

    private func shortcutRow(_ action: HotKeyAction, spec: Binding<HotKeySpec>) -> some View {
        SettingRow(action.displayName, help: status[action] ?? "Click, then press the new combination.") {
            HotKeyRecorderField(spec: spec) { message in
                status[action] = message
            }
            .frame(width: 130, height: 24)
        }
    }
}

// MARK: - About

private struct AboutSettingsView: View {
    private var version: String {
        let bundle = Bundle.main
        let short = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = bundle.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        VStack(spacing: Theme.Spacing.m) {
            Spacer()
            Image(systemName: "record.circle")
                .font(.system(size: 44, weight: .thin))
                .foregroundStyle(Theme.accent)
            Text("FrameRec")
                .font(.system(size: 22, weight: .semibold))
            Text("Version \(version)")
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.secondaryText)
            Text("A screen recorder that records the screen, not your CPU.")
                .font(Theme.Typography.body)
                .foregroundStyle(Theme.secondaryText)

            HStack(spacing: Theme.Spacing.m) {
                Button("Source") {
                    NSWorkspace.shared.open(URL(string: "https://github.com/udalink/framerec")!)
                }
                .buttonStyle(SecondaryButtonStyle())
                Button("Apache 2.0") {
                    NSWorkspace.shared.open(URL(string: "https://www.apache.org/licenses/LICENSE-2.0")!)
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            .padding(.top, Theme.Spacing.s)

            HStack(spacing: 6) {
                Text("Swift")
                Text("·")
                Text("ScreenCaptureKit")
                Text("·")
                Text("VideoToolbox")
                Text("·")
                Text("Metal")
            }
            .font(Theme.Typography.caption)
            .foregroundStyle(Theme.tertiaryText)

            Spacer()
        }
        .frame(maxWidth: .infinity)
        .padding(Theme.Spacing.xl)
    }
}
