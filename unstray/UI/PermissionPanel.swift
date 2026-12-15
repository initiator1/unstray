import SwiftUI

/// Explains window control before macOS asks for permission.
struct PermissionPanel: View {
    let onGrant: () -> Void
    let onLater: () -> Void

    @State private var appeared = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {

            ScreenDiagram(strayCount: 2, tint: D.attention)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 10) {
                Text("Let Unstray move windows")
                    .font(D.display(21))
                    .foregroundStyle(D.ink)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                Text("""
                Unstray checks where your windows are. With this permission, it can \
                bring an app forward or move a lost window back on its own.

                The recovery log stays on this Mac. You can turn this permission off \
                under Accessibility in System Settings.
                """)
                    .font(D.body(13.5))
                    .foregroundStyle(D.inkSoft)
                    .lineSpacing(3.5)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 11) {
                Button("Give permission", action: onGrant)
                    .buttonStyle(USButton(role: .primary, tint: D.attention))
                Button("Not yet", action: onLater)
                    .buttonStyle(USButton(role: .quiet))
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, D.pad)
        .padding(.top, 18)
        .padding(.bottom, 16)
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared ? 0 : 6)
        .usAnimation(appeared)
        .onAppear { appeared = true }
    }
}

/// Gives the same next step whether the macOS prompt is open or dismissed.
struct PermissionPendingPanel: View {
    let onRecheck: () -> Void
    let onOpenSettings: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Turn on unstray in Settings")
                .font(D.display(20))
                .foregroundStyle(D.ink)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            Text("""
            Open Accessibility under Privacy & Security in System Settings. \
            Turn on unstray, then come back here.
            """)
                .font(D.body(13.5))
                .foregroundStyle(D.inkSoft)
                .lineSpacing(3.5)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 11) {
                Button("Open Settings", action: onOpenSettings)
                    .buttonStyle(USButton(role: .primary, tint: D.attention))
                Button("Check again", action: onRecheck)
                    .buttonStyle(USButton(role: .quiet))
                Button("Later", action: onDismiss)
                    .buttonStyle(USButton(role: .quiet))
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, D.pad)
        .padding(.top, 18)
        .padding(.bottom, 16)
    }
}
