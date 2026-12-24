#if DEBUG
import ObjectiveC
import QuartzCore
import UIKit

/// `-SongbirdDebugDrawWaits`: names the layers that draw on the main thread and how long each took. A call stack of a
/// freeze only says that some layer waited for the graphics chip, not whose it was.
@MainActor
enum DrawWaits {
    private struct Drawn {
        var count = 0
        var total: CFTimeInterval = 0
        var longest: CFTimeInterval = 0
    }

    private static var drawn: [String: Drawn] = [:]
    private static var isRunning = false

    static func startIfRequested() {
        guard !isRunning, ProcessInfo.processInfo.arguments.contains("-SongbirdDebugDrawWaits") else { return }
        isRunning = true
        for kind in drawingLayers() { measure(kind) }
        let timer = Timer(timeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { report() } }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Every layer class of the system's that draws itself.
    private static func drawingLayers() -> [AnyClass] {
        var count: UInt32 = 0
        guard let classes = objc_copyClassList(&count) else { return [] }
        defer { free(UnsafeMutableRawPointer(classes)) }
        return (0..<Int(count)).map { classes[$0] }.filter { kind in
            let name = NSStringFromClass(kind)
            guard name.hasPrefix("RB") || name.contains("DrawingLayer") || name.contains("MetalLayer") else {
                return false
            }
            var parent: AnyClass? = kind
            while let step = parent, step != CALayer.self { parent = class_getSuperclass(step) }
            return parent != nil && kind != CALayer.self && ownDisplay(kind) != nil
        }
    }

    private static func ownDisplay(_ kind: AnyClass) -> Method? {
        var count: UInt32 = 0
        guard let methods = class_copyMethodList(kind, &count) else { return nil }
        defer { free(methods) }
        return (0..<Int(count)).map { methods[$0] }.first { method_getName($0) == #selector(CALayer.display) }
    }

    private static func measure(_ kind: AnyClass) {
        guard let method = ownDisplay(kind) else { return }
        typealias Display = @convention(c) (AnyObject, Selector) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Display.self)
        let measured: @convention(block) (AnyObject) -> Void = { layer in
            guard Thread.isMainThread else { return original(layer, #selector(CALayer.display)) }
            let began = CACurrentMediaTime()
            original(layer, #selector(CALayer.display))
            let took = CACurrentMediaTime() - began
            MainActor.assumeIsolated { note(layer as? CALayer, took: took) }
        }
        method_setImplementation(method, imp_implementationWithBlock(measured))
        print("DRAW follows \(NSStringFromClass(kind))")
    }

    private static func note(_ layer: CALayer?, took: CFTimeInterval) {
        guard let layer else { return }
        let owner = name(of: layer)
        var entry = drawn[owner] ?? Drawn()
        entry.count += 1
        entry.total += took
        entry.longest = max(entry.longest, took)
        drawn[owner] = entry
        if took > 0.012 {
            print("DRAW WAIT \(Int(took * 1000)) ms \(owner)")
            StallContext.note("drew \(owner) for \(Int(took * 1000)) ms")
        }
    }

    /// Its size and the views around it, which is enough to find it in the code.
    private static func name(of layer: CALayer) -> String {
        var views: [String] = []
        var above: CALayer? = layer
        while let step = above, views.count < 4 {
            if let view = step.delegate as? UIView {
                let kind = String(describing: type(of: view)).prefix(40)
                views.append("\(kind) \(Int(view.bounds.width))x\(Int(view.bounds.height))")
            }
            above = step.superlayer
        }
        let size = "\(Int(layer.bounds.width))x\(Int(layer.bounds.height))"
        return "\(type(of: layer)) \(size) in \(views.joined(separator: " < "))"
    }

    private static func report() {
        guard !drawn.isEmpty else { return }
        for (owner, entry) in drawn.sorted(by: { $0.value.total > $1.value.total }).prefix(5) {
            print(
                "DRAWN \(entry.count) times, \(Int(entry.total * 1000)) ms, longest \(Int(entry.longest * 1000)) ms: \(owner)"
            )
        }
        drawn = [:]
    }
}
#endif
