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
                SettingsSection(
                    "Pointer",
                    subtitle: "The pointer is written into the video while recording. Stopping the take is the last step; there is no cursor render afterwards."
                ) {
                    SettingRow("Mode") {
                        Picker("", selection: $model.settings.cursor.mode) {
                            Text("Native").tag(CursorMode.native)
                            Text("Click highlights").tag(CursorMode.enhanced)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 230)
                    }
                    RowDivider()
                    Text("Native uses the exact macOS pointer, including I-beam and resize cursors. Click highlights keeps that pointer and adds a ring only in the recorded video. Window recordings always use Native because a moving window makes screen-space rings unreliable.")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                }

                if model.settings.cursor.mode == .enhanced {
                    SettingsSection("Click ring") {
                        SettingRow("Size") {
                            Slider(value: $model.settings.cursor.clickHighlightRadius, in: 18...80, step: 1)
                                .frame(width: 180)
                            Text("\(Int(model.settings.cursor.clickHighlightRadius.rounded())) pt")
                                .font(Theme.Typography.mono)
                                .foregroundStyle(Theme.secondaryText)
                                .frame(width: 56, alignment: .trailing)
                        }
                        RowDivider()
                        SettingRow("Duration") {
                            Slider(
                                value: Binding(
                                    get: { model.settings.cursor.clickHighlightDuration.seconds },
                                    set: { model.settings.cursor.clickHighlightDuration = FrameTimestamp(seconds: $0) }
                                ),
                                in: 0.2...1.5,
                                step: 0.1
                            )
                            .frame(width: 180)
                            Text(String(format: "%.1f s", model.settings.cursor.clickHighlightDuration.seconds))
                                .font(Theme.Typography.mono)
                                .foregroundStyle(Theme.secondaryText)
                                .frame(width: 56, alignment: .trailing)
                        }
                    }
                }

                SettingsSection("Output") {
                    Text("One file, written in real time. FrameRec no longer keeps a cursor sidecar, a cursor-free raw copy, or a post-recording compose step.")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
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
                    "Live camera",
                    subtitle: "The camera is a real always-on-top window, captured directly by the screen recorder. What you arrange on screen is what lands in the file."
                ) {
                    SettingRow(
                        "Open when recording starts",
                        help: "Off by default. You can still open the camera from the menu at any time while recording."
                    ) {
                        Toggle("", isOn: $model.settings.camera.autoOpenDuringRecording).labelsHidden()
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
                    SettingRow("Default layout", help: "Used the first time you click Record Camera. The menu can switch layouts mid-recording.")
                    {
                        Picker("", selection: $model.settings.camera.defaultLayout) {
                            ForEach(CameraLayoutMode.allCases) { mode in
                                Text(LocalizedStringKey(mode.displayName)).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 180)
                    }
                    RowDivider()
                    SettingRow("Quality", help: "1080p30 is enough for a talking-head bubble and keeps the encoder idle. Device maximum is for 4K cameras.")
                    {
                        Picker("", selection: $model.settings.camera.quality) {
                            ForEach(CameraQuality.allCases) { quality in
                                Text(LocalizedStringKey(quality.displayName)).tag(quality)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 180)
                    }
                }

                SettingsSection("Appearance") {
                    SettingRow("Mirror preview", help: "Shows you the mirror image people expect from a selfie camera. The recording matches the preview.")
                    {
                        Toggle("", isOn: $model.settings.camera.mirrorsPreview).labelsHidden()
                    }
                    RowDivider()
                    SettingRow("White border", help: "A 2 pt outline keeps the bubble readable on light and dark backgrounds.")
                    {
                        Toggle("", isOn: $model.settings.camera.showsBorder).labelsHidden()
                    }
                    RowDivider()
                    SettingRow("Shadow") {
                        Toggle("", isOn: $model.settings.camera.showsShadow).labelsHidden()
                    }
                }

                SettingsSection("Sizes") {
                    SettingRow("Circle diameter", help: "Percentage of the screen height. The circle stays perfectly round.")
                    {
                        Slider(value: $model.settings.camera.circleDiameterRatio, in: 0.06...0.60, step: 0.01)
                            .frame(width: 180)
                        Text("\(Int((model.settings.camera.circleDiameterRatio * 100).rounded()))%")
                            .font(Theme.Typography.mono)
                            .foregroundStyle(Theme.secondaryText)
                            .frame(width: 46, alignment: .trailing)
                    }
                    RowDivider()
                    SettingRow("Rectangle width", help: "Percentage of the screen width.")
                    {
                        Slider(value: $model.settings.camera.rectangleWidthRatio, in: 0.08...0.90, step: 0.01)
                            .frame(width: 180)
                        Text("\(Int((model.settings.camera.rectangleWidthRatio * 100).rounded()))%")
                            .font(Theme.Typography.mono)
                            .foregroundStyle(Theme.secondaryText)
                            .frame(width: 46, alignment: .trailing)
                    }
                    RowDivider()
                    SettingRow("Rectangle aspect") {
                        Picker("", selection: $model.settings.camera.rectangleAspect) {
                            ForEach(CameraAspectRatio.allCases) { aspect in
                                Text(LocalizedStringKey(aspect.displayName)).tag(aspect)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 180)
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
