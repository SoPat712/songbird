import DesignSystem
import PlaybackEngine
import Player
import SongbirdModels
import SwiftUI

/// The clock beside Shuffle, Repeat and Autoplay, there while there is a queue to bring back. The queues are in a list
/// that grows out of it.
struct EarlierQueuesButton: View {
    let queues: [EarlierQueue]
    let color: Color
    /// As high as the buttons beside it.
    var side: CGFloat = 44
    let onBringBack: @MainActor (EarlierQueue.ID) -> Void
    @State private var isOpen = false

    var body: some View {
        Button {
            isOpen = true
        } label: {
            Image(systemName: "clock.arrow.circlepath")
                .font(.footnote.weight(.semibold))
                // Beside words of any size it stays a button's size.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(width: side, height: side)
                .glassEffect(.regular.tint(color.opacity(0.14)).interactive(), in: .circle)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(color)
        .accessibilityLabel("Earlier Queues")
        .popover(isPresented: $isOpen, arrowEdge: .top) {
            EarlierQueueList(queues: queues) { id in
                isOpen = false
                onBringBack(id)
            }
        }
        #if DEBUG
        // `-SongbirdDebugEarlierQueues` (test builds): opens the list by itself, for a picture of it.
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-SongbirdDebugEarlierQueues"),
                (try? await Task.sleep(for: .seconds(1))) != nil
            else { return }
            isOpen = true
        }
        #endif
    }
}

private struct EarlierQueueList: View {
    let queues: [EarlierQueue]
    let onPick: @MainActor (EarlierQueue.ID) -> Void

    private static let coverSide: CGFloat = 40
    private static let rowHeight: CGFloat = 56

    var body: some View {
        let now = Date.now
        MarkedChoiceList(
            names: queues.map(\.displayTitle), details: queues.map { $0.detail(now: now) },
            usualHeight: CGFloat(queues.count) * Self.rowHeight,
            besideWords: Self.coverSide + MarkedChoice.spacing + 2 * MarkedChoice.margin
        ) {
            ForEach(queues) { row($0, now: now) }
        }
    }

    private func row(_ queue: EarlierQueue, now: Date) -> some View {
        Button {
            onPick(queue.id)
        } label: {
            HStack(spacing: MarkedChoice.spacing) {
                ArtworkImage(
                    url: queue.track.artworkURL, item: queue.track.coverItem, cornerRadius: SongbirdRadius.coverRow
                )
                .frame(width: Self.coverSide, height: Self.coverSide)
                .accessibilityHidden(true)
                EarlierQueueWords(title: queue.displayTitle, detail: queue.detail(now: now))
            }
            .padding(.horizontal, MarkedChoice.margin)
            .frame(minHeight: Self.rowHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityValue(
            queue.context == nil ? "" : "Stopped at \(MediaTitleFormatting.song(queue.track.title))")
    }
}

private struct EarlierQueueWords: View {
    let title: String
    let detail: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: title)
                .font(.body)
            Text(verbatim: detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension EarlierQueue {
    /// The album, playlist or other list it was started from; without one, the song it stopped at.
    fileprivate var displayTitle: String { context?.displayTitle ?? MediaTitleFormatting.song(track.title) }

    /// "12 songs · Yesterday"
    fileprivate func detail(now: Date) -> String {
        "\(HomeFormatting.songCount(songCount)) · \(HomeFormatting.relativeTime(stoppedAt, now: now))"
    }
}

#if DEBUG
extension [EarlierQueue] {
    /// Made-up earlier queues for the fixture routes: a long title, one queued by hand, and four different days.
    static let samples: [EarlierQueue] = {
        func queue(
            _ context: QueueContext?, _ songCount: Int, _ title: String, _ artist: String, hoursAgo: Double
        ) -> EarlierQueue {
            EarlierQueue(
                context: context, songCount: songCount,
                track: PlayableTrack(id: "earlier-\(title)", title: title, artist: artist, duration: 214),
                stoppedAt: .now.addingTimeInterval(-3_600 * hoursAgo))
        }
        return [
            queue(QueueContext(kind: .album, title: "Paper Moons"), 12, "Cartographer", "Juno Reyes", hoursAgo: 0.1),
            queue(
                QueueContext(kind: .playlist, title: "Long Way Home, Windows Down (Summer Edition)"), 148,
                "Evening Tide", "The Tidelines", hoursAgo: 24),
            queue(nil, 5, "Northern Lights", "Ada Mirren", hoursAgo: 72),
            queue(QueueContext(kind: .mix, title: "Ember Season Radio"), 50, "Afterglow", "Ada Mirren", hoursAgo: 300),
        ]
    }()
}
#endif
