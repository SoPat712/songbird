import Observation
import SwiftUI
import UIKit

/// The shape a sheet has on an iPad, where it floats in the middle of the window. A phone's detents don't fit there:
/// they leave the sheet low in the window, under a grabber that has nothing to pull it to.
enum PadSheetShape {
    /// As tall as what it holds, at the width of the system's forms: a few rows or one question. `about` is the
    /// height it opens at, before its content has been measured (`reportsSheetHeight`).
    case fitted(about: CGFloat)
    /// The system's form, for a list that can be long.
    case form
    /// Nearly as tall as the window, and wide enough for two columns of cards as wide as a phone's.
    case wide
}

enum SheetLayout {
    /// A settings page's width on an iPad with its margins: past it a row's value stands too far from its name.
    static let readingWidth: CGFloat = 592
    /// Two cards as wide as they are on a phone, the space between them and the page's margins.
    static let wideWidth: CGFloat = 760
    /// The one button that answers a sheet: across the whole of it, it was a bar and not a button.
    static let buttonWidth: CGFloat = 340
    /// The least room, inside the page's margins, for two columns that aren't narrower than a small phone's cards.
    static let twoColumnWidth: CGFloat = 700
}

/// The system's page, widened to hold two columns.
private struct WideSheetSizing: PresentationSizing {
    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        var size = PagePresentationSizing.page.proposedSize(for: root, context: context)
        size.width = SheetLayout.wideWidth
        return size
    }
}

/// The height a fitted sheet's scrolling content asks for. A scroll view takes any height it is offered, and a
/// navigation stack doesn't pass its page's height on, so the page reports it here.
@MainActor
@Observable
final class FittedSheetHeight {
    fileprivate(set) var height: CGFloat?
}

extension EnvironmentValues {
    /// Set inside a sheet that is as tall as what it holds; nil everywhere else.
    @Entry fileprivate var fittedSheetHeight: FittedSheetHeight?
}

private struct FittedHeight: ViewModifier {
    let estimate: CGFloat
    @State private var measured = FittedSheetHeight()

    func body(content: Content) -> some View {
        content
            .environment(\.fittedSheetHeight, measured)
            .frame(idealHeight: measured.height ?? estimate)
    }
}

private struct FittedPadSheet: ViewModifier {
    let estimate: CGFloat

    func body(content: Content) -> some View {
        content
            .modifier(FittedHeight(estimate: estimate))
            .presentationSizing(FormPresentationSizing.form.fitted(horizontal: false, vertical: true))
    }
}

/// Reports the scrolled content with the bars above and below it. The keyboard counts as one of those bars while it
/// is up, so the sheet keeps its height until it has gone.
private struct ReportsSheetHeight: ViewModifier {
    let sheet: FittedSheetHeight
    @State private var latest: CGFloat = 0
    @State private var isKeyboardUp = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                (geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom).rounded(.up)
            } action: { _, height in
                latest = height
                report()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                isKeyboardUp = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                isKeyboardUp = false
                report()
            }
    }

    private func report() {
        guard !isKeyboardUp, latest > 0, sheet.height != latest else { return }
        sheet.height = latest
    }
}

/// The grabber of a phone's sheet. An iPad's floats in the middle of the window, with nothing to pull it to.
struct SheetGrabber: ViewModifier {
    func body(content: Content) -> some View {
        content.presentationDragIndicator(ThisDevice.isPad ? .automatic : .visible)
    }
}

private struct SheetCorners: ViewModifier {
    let radius: CGFloat?

    func body(content: Content) -> some View {
        if let radius {
            content.presentationCornerRadius(radius)
        } else {
            content
        }
    }
}

private struct ReportsSheetHeightWhenFitted: ViewModifier {
    @Environment(\.fittedSheetHeight) private var sheet

    func body(content: Content) -> some View {
        if let sheet {
            content.modifier(ReportsSheetHeight(sheet: sheet))
        } else {
            content
        }
    }
}

/// Gives the controller of the sheet it stands in the dark look: the keyboard, the menus and the messages that open from
/// the sheet follow it, and nothing outside the sheet does.
private struct DarkSheetController: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Holder { Holder() }

    func updateUIViewController(_ controller: Holder, context: Context) {}

    final class Holder: UIViewController {
        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            darken()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            darken()
        }

        private func darken() {
            var sheet: UIViewController = self
            while let parent = sheet.parent { sheet = parent }
            guard sheet.presentingViewController != nil else { return }
            sheet.overrideUserInterfaceStyle = .dark
        }
    }
}

extension View {
    /// Makes a whole sheet dark. `preferredColorScheme` did that too, but for a sheet opened from a button in a page's
    /// top bar it reached the window first: the page turned dark for a moment, then light again as the sheet came up.
    func darkSheet() -> some View {
        environment(\.colorScheme, .dark)
            .background { DarkSheetController().accessibilityHidden(true) }
    }

    /// A sheet's shape: `phone` are the heights it rests at on a phone, with a grabber, and `pad` its shape on an
    /// iPad. It goes on the outermost view of the sheet. An iPad's sheets keep the system's corners, except where
    /// `padCornerRadius` says that the sheet draws a background with corners of its own.
    @ViewBuilder
    func sheetShape(
        phone: Set<PresentationDetent>, cornerRadius: CGFloat? = nil, pad: PadSheetShape,
        padCornerRadius: CGFloat? = nil
    ) -> some View {
        if ThisDevice.isPad {
            padSheetShape(pad)
                .modifier(SheetCorners(radius: padCornerRadius))
        } else {
            presentationDetents(phone)
                .presentationDragIndicator(.visible)
                .modifier(SheetCorners(radius: cornerRadius))
        }
    }

    /// The shape on an iPad of a sheet that has a phone's ordinary shape on a phone.
    @ViewBuilder
    func padSheetShape(_ shape: PadSheetShape) -> some View {
        if ThisDevice.isPad {
            switch shape {
            case .fitted(let estimate): modifier(FittedPadSheet(estimate: estimate))
            case .form: presentationSizing(.form)
            case .wide: presentationSizing(WideSheetSizing())
            }
        } else {
            self
        }
    }

    /// The shape of a popover from the button that opened it: `width` wide and as tall as what it holds, which
    /// reports its height as in a fitted sheet.
    func fittedPopover(width: CGFloat, about estimate: CGFloat) -> some View {
        frame(width: width)
            .modifier(FittedHeight(estimate: estimate))
            .presentationSizing(.fitted)
            .presentationCompactAdaptation(.popover)
    }

    /// Goes on a button that fills a phone's width, so it doesn't fill an iPad's.
    func padButtonWidth() -> some View {
        frame(maxWidth: ThisDevice.isPad ? SheetLayout.buttonWidth : .infinity)
    }

    /// Goes on the scroll view, list or form of a page that can stand in a fitted sheet, and does nothing elsewhere.
    func reportsSheetHeight() -> some View {
        modifier(ReportsSheetHeightWhenFitted())
    }

    /// Keeps a page's cards, and the title above them, at a comfortable width in the middle of an iPad's sheet. It
    /// goes on the content of a scroll view, so the space beside the cards still scrolls the page; a list takes it
    /// as a whole. Phones don't change.
    @ViewBuilder
    func padReadingWidth() -> some View {
        if ThisDevice.isPad {
            frame(maxWidth: SheetLayout.readingWidth)
                .frame(maxWidth: .infinity)
        } else {
            self
        }
    }
}
