import Darwin

/// Private and undocumented frameworks we load at runtime. Never linked at build time:
/// a missing symbol must disable a feature, not crash the app (docs/reference/private-apis.md).
public enum PrivateLibrary: String {
    case skyLight = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    case displayServices = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    case coreDisplay = "/System/Library/PrivateFrameworks/CoreDisplay.framework/CoreDisplay"
    case ioKit = "/System/Library/Frameworks/IOKit.framework/IOKit"
}

public protocol SymbolResolver: Sendable {
    func resolve(_ name: String, in library: PrivateLibrary) -> UnsafeMutableRawPointer?
}

/// Production resolver. dlopen handles are never closed: the libraries are system ones.
/// Every service loads its functions once in `init` into stored properties, so the
/// per-call dlopen here is cheap; tests substitute a stub resolver.
public struct DlsymResolver: SymbolResolver {
    public init() {}

    public func resolve(_ name: String, in library: PrivateLibrary) -> UnsafeMutableRawPointer? {
        guard let handle = dlopen(library.rawValue, RTLD_LAZY | RTLD_LOCAL),
              let sym = dlsym(handle, name) else {
            Log.privateAPI.error("Missing symbol \(name, privacy: .public) in \(library.rawValue, privacy: .public)")
            return nil
        }
        return sym
    }
}

extension SymbolResolver {
    func load<T>(_ name: String, from library: PrivateLibrary, as type: T.Type) -> T? {
        resolve(name, in: library).map { unsafeBitCast($0, to: type) }
    }
}
