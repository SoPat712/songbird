import DesignSystem
import ServerKit
import SongbirdModels
import SwiftUI
import UIKit

/// The "allstarr" chip beside allstarr's sections, with allstarr's own mark from the server: a one-color glyph,
/// tinted like the chip's text. The star stands in until it arrives, and on servers without icons.
struct AllstarrBrandChip: View {
    @Environment(ItemFactsStore.self) private var factsStore: ItemFactsStore?
    @Environment(\.displayScale) private var displayScale
    @State private var mark: Image?

    var body: some View {
        AllstarrChip(mark: mark)
            .task(id: factsStore?.generation) {
                guard let factsStore else { return }
                // The mark's thin middle ring needs every pixel at caption size.
                let pixels = Int((14 * displayScale).rounded(.up))
                let provider = DetailServicesRow.serviceProvider(id: "allstarr", name: "allstarr")
                guard let data = await factsStore.providerIcon(provider, glyph: true, pixelSize: pixels),
                    let image = UIImage(data: data, scale: displayScale)
                else { return }
                mark = Image(uiImage: image.withRenderingMode(.alwaysTemplate))
            }
    }
}
