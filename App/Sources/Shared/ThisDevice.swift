import SwiftUI
import UIKit

/// The device the app runs on, in the words the listener reads: "this iPhone" on a phone, "this iPad" on a tablet.
/// The product names are not translated, so they can stand inside a sentence. Settings said "this iPhone" on an
/// iPad in nine places until 2026-11-30.
@MainActor
enum ThisDevice {
    static var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// "iPhone" or "iPad", for a sentence: "Downloads stay on this iPad".
    static var name: String { isPad ? "iPad" : "iPhone" }

    /// The name of the page of what is kept here, and of everything that points to it.
    static var onThis: String { isPad ? String(localized: "On this iPad") : String(localized: "On this iPhone") }
}
