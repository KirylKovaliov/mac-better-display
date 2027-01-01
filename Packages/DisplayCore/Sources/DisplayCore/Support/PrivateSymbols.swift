import Darwin

/// Private and undocumented frameworks we load at runtime. Never linked at build time:
/// a missing symbol must disable a feature, not crash the app (docs/reference/private-apis.md).
public enum PrivateLibrary: String, Sendable {
    case skyLight = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    case displayServices = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    /// macOS 27 moved CoreDisplay from PrivateFrameworks to the public directory.
    case coreDisplay = "/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay"
    /// Host of the undocumented `CGDisplaySetDisplayMain` on older macOS (removed in 27).
    case coreGraphics = "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"
    case ioKit = "/System/Library/Frameworks/IOKit.framework/IOKit"

    /// Locations tried after the primary path when the OS layout differs (docs/reference/private-apis.md).
    var alternatePaths: [String] {
        switch self {
        case .coreDisplay: ["/System/Library/PrivateFrameworks/CoreDisplay.framework/CoreDisplay"]
        default: []
        }
    }
}

public protocol SymbolResolver: Sendable {
    func resolve(_ name: String, in library: PrivateLibrary) -> UnsafeMutableRawPointer?
}

/// One private function the app resolves at runtime. The registry exists so
/// diagnostics can report availability (docs/phases/08-polish-and-release.md,
/// task 8.4) and so task 8.5 can test the missing-symbol fallbacks one by one.
public struct PrivateSymbol: Sendable, Hashable {
    public let library: PrivateLibrary
    public let name: String

    public init(library: PrivateLibrary, name: String) {
        self.library = library
        self.name = name
    }

    /// Everything currently loaded anywhere in the core (grep `resolver.load(` to update).
    public static let all: [PrivateSymbol] = [
        PrivateSymbol(library: .skyLight, name: "CGSConfigureDisplayEnabled"),
        PrivateSymbol(library: .coreGraphics, name: "CGDisplaySetDisplayMain"),
        PrivateSymbol(library: .skyLight, name: "CGDisplaySetDisplayMain"),
        PrivateSymbol(library: .displayServices, name: "DisplayServicesGetBrightness"),
        PrivateSymbol(library: .displayServices, name: "DisplayServicesSetBrightness"),
        PrivateSymbol(library: .displayServices, name: "DisplayServicesCanChangeBrightness"),
        PrivateSymbol(library: .coreDisplay, name: "CoreDisplay_DisplayCreateInfoDictionary"),
        PrivateSymbol(library: .ioKit, name: "IOAVServiceCreateWithService"),
        PrivateSymbol(library: .ioKit, name: "IOAVServiceReadI2C"),
        PrivateSymbol(library: .ioKit, name: "IOAVServiceWriteI2C"),
    ]
}

/// Production resolver. dlopen handles are never closed: the libraries are system ones.
/// Every service loads its functions once in `init` into stored properties, so the
/// per-call dlopen here is cheap; tests substitute a stub resolver.
public struct DlsymResolver: SymbolResolver {
    public init() {}

    public func resolve(_ name: String, in library: PrivateLibrary) -> UnsafeMutableRawPointer? {
        for path in [library.rawValue] + library.alternatePaths {
            if let handle = dlopen(path, RTLD_LAZY | RTLD_LOCAL), let sym = dlsym(handle, name) {
                return sym
            }
        }
        Log.privateAPI.error("Missing symbol \(name, privacy: .public) in \(library.rawValue, privacy: .public)")
        return nil
    }
}

extension SymbolResolver {
    func load<T>(_ name: String, from library: PrivateLibrary, as type: T.Type) -> T? {
        resolve(name, in: library).map { unsafeBitCast($0, to: type) }
    }
}
