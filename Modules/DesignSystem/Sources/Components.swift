import SwiftUI

/// The full-width primary button used in onboarding and sheets.
public struct PrimaryButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 54)
            .foregroundStyle(SongbirdColor.onAccent)
            .background(SongbirdColor.accent, in: .capsule)
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

/// The tinted secondary button ("Use Quick Connect", "Shuffle").
public struct TintedButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 54)
            .foregroundStyle(SongbirdColor.accent)
            .background(SongbirdColor.accentTint, in: .capsule)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

public extension ButtonStyle where Self == PrimaryButtonStyle {
    static var songbirdPrimary: PrimaryButtonStyle { PrimaryButtonStyle() }
}

public extension ButtonStyle where Self == TintedButtonStyle {
    static var songbirdTinted: TintedButtonStyle { TintedButtonStyle() }
}

/// A round profile image, falling back to an initial while loading or when no image is available.
public struct InitialAvatar: View {
    let name: String
    let imageURL: URL?
    let size: CGFloat
    let color: Color

    @Environment(\.displayScale) private var displayScale
    @State private var loadedImage: ArtworkDecodedImage?
    @State private var loadedURL: URL?

    /// Creates an avatar backed by the shared artwork cache.
    public init(name: String, imageURL: URL? = nil, size: CGFloat = 44, color: Color = SongbirdColor.accent) {
        self.name = name
        self.imageURL = imageURL
        self.size = size
        self.color = color
    }

    public var body: some View {
        let request = ArtworkImageRequest(
            url: imageURL, size: CGSize(width: size, height: size), scale: displayScale,
            authorizationRevision: ArtworkPipeline.shared.requestRevision(for: imageURL)
        )
        // A recreated avatar shows a memory hit on its first frame, like artwork does, instead of flashing its initial.
        let image = ArtworkPipeline.shared.cachedImage(for: request) ?? (loadedURL == imageURL ? loadedImage : nil)
        ZStack {
            color
            if let image {
                Image(decorative: image.image, scale: displayScale)
                    .resizable()
                    .scaledToFill()
            } else {
                Text(name.prefix(1).uppercased())
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .accessibilityHidden(true)
        .task(id: request) {
            if loadedURL != request.url {
                loadedImage = nil
                loadedURL = nil
            }
            guard let url = request.url, request.pixelSize > 0 else { return }
            if let image = ArtworkPipeline.shared.cachedImage(for: request) {
                loadedImage = image
                loadedURL = url
                return
            }
            do {
                let image = try await ArtworkPipeline.shared.image(for: url, pixelSize: request.pixelSize)
                try Task.checkCancellation()
                loadedImage = image
                loadedURL = url
            } catch {
                // Missing and failed images retain the user's initial.
            }
        }
        .onDisappear {
            loadedImage = nil
            loadedURL = nil
        }
    }
}

#Preview("Profile images and initials") {
    HStack(spacing: 16) {
        InitialAvatar(name: "Alex", size: 36)
        InitialAvatar(name: "Maya", size: 60, color: .gray)
        InitialAvatar(name: "Sam", imageURL: URL(string: "https://example.test/missing-image"), size: 40)
    }
    .padding(20)
}

/// The small "allstarr" chip shown next to allstarr-powered sections.
public struct AllstarrChip: View {
    public init() {}

    public var body: some View {
        Label("allstarr", systemImage: "star.fill")
            .font(.caption.weight(.semibold))
            .labelStyle(.titleAndIcon)
            .imageScale(.small)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color(.secondarySystemFill), in: .capsule)
    }
}

/// Page dots for the onboarding intro.
public struct PageDots: View {
    let count: Int
    let current: Int

    public init(count: Int, current: Int) {
        self.count = count
        self.current = current
    }

    public var body: some View {
        HStack(spacing: 7) {
            ForEach(0..<count, id: \.self) { index in
                Capsule()
                    .fill(index == current ? SongbirdColor.accent : Color(.systemGray4))
                    .frame(width: index == current ? 18 : 7, height: 7)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Page \(current + 1) of \(count)")
    }
}
