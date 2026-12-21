import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

/// The "allstarr" chip beside allstarr's sections, with allstarr's own full-color mark from the server (the record);
/// its one-color glyph, tinted like the chip's text, read as plain rings at caption size. The glyph stands in where
/// the colored mark can't be had, and the star until either arrives and on servers without icons.
struct AllstarrBrandChip: View {
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.displayScale) private var displayScale
    @State private var mark: Image?
    @State private var isColored = false

    var body: some View {
        AllstarrChip(mark: mark, tintsMark: !isColored)
            .task(id: factsStore?.generation) {
                guard let factsStore else { return }
                // The mark's thin middle ring needs every pixel at caption size.
                let pixels = Int((14 * displayScale).rounded(.up))
                let provider = DetailServicesRow.serviceProvider(id: "allstarr", name: "allstarr")
                if let key = factsStore.providerIconCacheKey(provider, glyph: false, pixelSize: pixels),
                    let colored = await SongProviderIconCache.shared.image(
                        for: key, pixelSize: pixels, load: { await factsStore.providerIcon(provider) })
                {
                    mark = Image(uiImage: colored)
                    isColored = true
                    return
                }
                guard let data = await factsStore.providerIcon(provider, glyph: true, pixelSize: pixels),
                    let image = UIImage(data: data, scale: displayScale)
                else { return }
                mark = Image(uiImage: image.withRenderingMode(.alwaysTemplate))
                isColored = false
            }
    }
}
