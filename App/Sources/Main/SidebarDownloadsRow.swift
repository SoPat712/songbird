import DesignSystem
import Player
import SwiftUI

/// The downloads going on, at the foot of the iPad's sidebar: how many songs are left over a thin bar, or what they
/// wait for. It is only there while something is left, and opens the songs on the iPad.
struct SidebarDownloadsRow: View {
    let action: @MainActor () -> Void
    @State private var downloads = DownloadManager.shared
    @State private var run = DownloadRun()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let status = Self.debugStatus ?? DownloadsQueueStatus(downloads)
        VStack(spacing: 0) {
            if status.left > 0 {
                Button(action: action) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(status.line)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .contentTransition(.numericText(countsDown: true))
                        bar
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(status.line)
                .accessibilityValue(run.fraction.formatted(.percent.precision(.fractionLength(0))))
                .accessibilityHint("Shows the songs on this \(ThisDevice.name)")
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : SongbirdMotion.quick, value: status.left)
        .onChange(of: status.left, initial: true) { _, left in
            run.update(left: left)
            #if DEBUG
            if Self.debugStatus != nil { run = DownloadRun(total: 40, left: left) }
            #endif
        }
    }

    private var bar: some View {
        Capsule()
            .fill(.quaternary)
            .overlay {
                GeometryReader { geometry in
                    Capsule()
                        .fill(SongbirdColor.accent)
                        .frame(width: max(3, geometry.size.width * run.fraction))
                }
            }
            .frame(height: 3)
    }

    /// `-SongbirdDebugSidebarDownloads`: the row with 12 of 40 songs left, without downloading any.
    private static let debugStatus: DownloadsQueueStatus? = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-SongbirdDebugSidebarDownloads")
            ? DownloadsQueueStatus(left: 12) : nil
        #else
        nil
        #endif
    }()
}
