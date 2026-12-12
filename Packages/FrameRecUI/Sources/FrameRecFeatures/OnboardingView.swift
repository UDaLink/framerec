import SwiftUI
import AppKit
import FrameRecCore
import FrameRecSystem
import FrameRecDesignSystem

/// First-launch permission flow.
///
/// Each permission is asked for with a reason attached. macOS only ever shows the
/// screen-recording prompt once per binary; after that, the only path is System
/// Settings, which is why every row carries a "Open Settings" escape hatch rather
/// than a second "Grant" button that would silently do nothing.
public struct OnboardingView: View {
    private let permissions: PermissionService
    private let onFinish: () -> Void
    @State private var statuses: [PermissionKind: PermissionStatus] = [:]
    @State private var isRequesting = false

    public init(permissions: PermissionService = SystemPermissionService(), onFinish: @escaping () -> Void) {
        self.permissions = permissions
        self.onFinish = onFinish
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.l) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Welcome to FrameRec")
                    .font(.system(size: 24, weight: .semibold))
                Text("Three permissions, each used for exactly one thing.")
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.secondaryText)
            }

            VStack(spacing: 0) {
                permissionRow(.screenRecording, required: true)
                RowDivider()
                permissionRow(.microphone, required: false)
                RowDivider()
                permissionRow(.camera, required: false)
            }
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous)
                    .fill(Theme.elevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous)
                    .strokeBorder(Theme.separator.opacity(0.6), lineWidth: 1)
            )

            Text("If macOS already shows the permission as granted but FrameRec still cannot see your screen, quit and reopen the app once. macOS ties the grant to the exact build of the app.")
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)

            Spacer()

            HStack {
                Spacer()
                Button("Continue") {
                    onFinish()
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(statuses[.screenRecording]?.isUsable != true)
            }
        }
        .padding(Theme.Spacing.xl)
        .frame(width: 520, height: 440)
        .onAppear { refresh() }
    }

    private func permissionRow(_ kind: PermissionKind, required: Bool) -> some View {
        HStack(alignment: .top, spacing: Theme.Spacing.m) {
            Image(systemName: icon(for: kind))
                .font(.system(size: 16))
                .foregroundStyle(Theme.accent)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(LocalizedStringKey(kind.displayName))
                        .font(.system(size: 13, weight: .medium))
                    if required {
                        StatusPill("required", color: Theme.accent)
                    } else {
                        StatusPill("optional", color: Theme.tertiaryText)
                    }
                }
                Text(LocalizedStringKey(kind.rationale))
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: Theme.Spacing.s)

            if statuses[kind]?.isUsable == true {
                Label("Granted", systemImage: "checkmark.circle.fill")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.green)
                    .font(.system(size: 16))
            } else {
                Button(statuses[kind] == .denied ? "Open Settings" : "Grant") {
                    Task { await request(kind) }
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(isRequesting)
            }
        }
        .padding(Theme.Spacing.m)
    }

    private func icon(for kind: PermissionKind) -> String {
        switch kind {
        case .screenRecording: return "rectangle.dashed.badge.record"
        case .microphone: return "mic"
        case .camera: return "camera"
        case .accessibility: return "cursorarrow.click"
        }
    }

    private func request(_ kind: PermissionKind) async {
        isRequesting = true
        let result = await permissions.request(kind)
        await MainActor.run {
            statuses[kind] = result
            isRequesting = false
            if result != .granted, statuses[kind] == .denied {
                permissions.openSystemSettings(for: kind)
            }
        }
    }

    private func refresh() {
        for kind in [PermissionKind.screenRecording, .microphone, .camera] {
            statuses[kind] = permissions.status(of: kind)
        }
    }
}
