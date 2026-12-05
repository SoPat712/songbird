import SongbirdModels
import Player
import ServerKit
import SwiftUI

/// Asks allstarr where the queue's songs come from as soon as the queue changes, so Up next opens with its
/// source badges already in place instead of filling them in row by row.
struct QueueFactsPrefetch: ViewModifier {
    @Environment(PlayerController.self) private var player
    @Environment(AccountManager.self) private var accounts
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?

    func body(content: Content) -> some View {
        content.onChange(of: songIds, initial: true) { _, ids in
            prepareNowPlayingBatch(player: player, accounts: accounts)
            factsStore?.prefetch(ids)
        }
    }

    /// What Up next shows first: the next songs, the playing one and the most recent history.
    private var songIds: [String] {
        let queue = player.queue
        // A long queue holds thousands of songs; only the first hundred are read, without copying the rest.
        let upcoming = [queue.playingNext, queue.continuePlaying, queue.autoplay].lazy.joined().prefix(100)
        return (queue.history.suffix(30) + (queue.current.map { [$0] } ?? []) + upcoming).map(\.track.id)
    }
}
