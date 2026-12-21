import CoreGraphics
import Foundation

/// Brightness through the private DisplayServices framework
/// (docs/reference/private-apis.md, «DisplayServices: яркость встроенного экрана»).
/// Works for the built-in display and Apple panels; everything else answers
/// `canChangeBrightness == false` and needs DDC (phase 4).
public struct DisplayServicesBrightness: Sendable {
    private typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias CanChangeFn = @convention(c) (CGDirectDisplayID) -> Bool

    private let getFn: GetFn?
    private let setFn: SetFn?
    private let canChangeFn: CanChangeFn?

    public init(resolver: SymbolResolver = DlsymResolver()) {
        getFn = resolver.load("DisplayServicesGetBrightness", from: .displayServices, as: GetFn.self)
        setFn = resolver.load("DisplayServicesSetBrightness", from: .displayServices, as: SetFn.self)
        canChangeFn = resolver.load("DisplayServicesCanChangeBrightness", from: .displayServices,
                                    as: CanChangeFn.self)
    }

    public var isAvailable: Bool { getFn != nil && setFn != nil }

    /// Brightness 0…1 or nil when unsupported/the symbols are missing.
    public func brightness(for id: CGDirectDisplayID) -> Float? {
        guard let getFn else { return nil }
        var value: Float = 0
        guard getFn(id, &value) == noErr else { return nil }
        return value
    }

    /// Returns false when the call failed or the symbols are missing.
    @discardableResult
    public func setBrightness(_ value: Float, for id: CGDirectDisplayID) -> Bool {
        guard let setFn else { return false }
        return setFn(id, min(max(value, 0), 1)) == noErr
    }

    /// False for panels DisplayServices cannot control (third-party monitors).
    public func canChangeBrightness(for id: CGDirectDisplayID) -> Bool {
        guard let canChangeFn else { return false }
        return canChangeFn(id)
    }
}
