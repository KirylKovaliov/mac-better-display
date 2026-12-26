import CoreGraphics
import Foundation

/// Opens a DDC transport for a display (production: `DDCServiceLocator` + IOAVService;
/// tests: scripted fakes). nil — this display has no DDC/CI service.
/// Main-actor: service matching is cheap IORegistry reads, same rule as `DDCServiceLocator`.
@MainActor
public protocol DDCTransportProviding: Sendable {
    func transport(for display: DisplayState) -> (any DDCTransport)?
}

/// Production provider: matches the `DCPAVServiceProxy` service by port token or EDID
/// UUID (docs/reference/ddc.md, «Finding services»).
public struct IOAVTransportProvider: DDCTransportProviding {
    public init() {}

    public func transport(for display: DisplayState) -> (any DDCTransport)? {
        DDCServiceLocator.transport(for: display.id)?.transport
    }
}

/// Keeps one `DDCChannel` per connected DDC-capable display (docs/phases/04 task 4.2).
/// Subscribed at `.hardware`: channels are created when a monitor appears and dropped
/// when it disappears, so nothing ever writes to a service of a disconnected monitor.
/// On connect the channel reads the capability set (0x10, 0x62, 0x8D); contrast 0x12 is
/// deliberately not read — on the LG panels it answers as an ambient-light sensor
/// (hardware.md, phase 1), so a «contrast» slider built on it would lie.
///
/// `BrightnessRouter` (`.brightness`) consumes `support(for:)` and pushes
/// `DisplayCapabilities` into the snapshot; this class never touches the hub itself.
@MainActor
public final class DDCManager {
    /// Fires after the channels or the capability set of a display changed.
    public var onSupportChanged: (@MainActor (DisplayIdentity) -> Void)?

    private let hub: SnapshotHub
    private let provider: any DDCTransportProviding
    private let timing: DDCChannelTiming

    private var channels: [DisplayIdentity: DDCChannel] = [:]
    private var supports: [DisplayIdentity: DDCSupport] = [:]
    private var capabilityReads: [DisplayIdentity: Task<Void, Never>] = [:]
    private var token: SubscriptionToken?
    private var screensAsleep = false

    public init(hub: SnapshotHub, provider: any DDCTransportProviding, timing: DDCChannelTiming = .default) {
        self.hub = hub
        self.provider = provider
        self.timing = timing
    }

    public func start() {
        guard token == nil else { return }
        token = hub.subscribe(.hardware) { [weak self] change in
            self?.reconcile(with: change.current)
        }
    }

    public func stop() {
        token?.cancel()
        token = nil
        capabilityReads.values.forEach { $0.cancel() }
        capabilityReads.removeAll()
        channels.removeAll()
    }

    public func channel(for identity: DisplayIdentity) -> DDCChannel? { channels[identity] }
    public func support(for identity: DisplayIdentity) -> DDCSupport? { supports[identity] }

    /// Screens asleep → every channel pauses; nothing may hit I2C (the monitor can
    /// wake up or hang, ddc.md). On resume the capability set is re-read; the app
    /// calls this at least 2 s after wake (ddc.md timing rule).
    public func setScreenSleepPaused(_ paused: Bool) {
        guard paused != screensAsleep else { return }
        screensAsleep = paused
        for (identity, channel) in channels {
            Task { [weak self] in
                await channel.setPaused(paused)
                guard !paused, let self else { return }
                self.readCapabilities(identity: identity, channel: channel)
            }
        }
    }

    // MARK: - Control

    public func setBrightness(_ fraction: Double, for identity: DisplayIdentity) {
        writeNormalized(fraction, vcp: .brightness, max: supports[identity]?.brightness?.max, for: identity)
    }

    public func setVolume(_ fraction: Double, for identity: DisplayIdentity) {
        writeNormalized(fraction, vcp: .volume, max: supports[identity]?.volume?.max, for: identity)
    }

    /// VCP 0x8D is an enum, not a range: 1 mutes, 2 unmutes (confirmed on the LGs,
    /// hardware.md: they answer 2 = unmuted).
    public func setMute(_ muted: Bool, for identity: DisplayIdentity) {
        guard let channel = channels[identity] else { return }
        channel.write(VCPCode.mute.rawValue, value: muted ? 1 : 2)
        supports[identity]?.mute = muted
        onSupportChanged?(identity)  // the menu shows the mute state from the snapshot
    }

    /// Current feature value 0…1 from the channel cache without touching the bus —
    /// menu sliders must not poll the monitor when the menu opens (task 4.7).
    public func cachedFraction(_ vcp: VCPCode, for identity: DisplayIdentity) async -> Double? {
        guard let channel = channels[identity] else { return nil }
        guard let value = await channel.cached(vcp.rawValue), value.max > 0 else { return nil }
        return Double(value.current) / Double(value.max)
    }

    private func writeNormalized(_ fraction: Double, vcp: VCPCode, max maximum: UInt16?,
                                 for identity: DisplayIdentity) {
        guard let channel = channels[identity], let maximum, maximum > 0 else { return }
        let scaled = min(max(fraction, 0), 1) * Double(maximum)
        channel.write(vcp.rawValue, value: UInt16(scaled.rounded()))
    }

    // MARK: - Lifecycle

    private func reconcile(with snapshot: SystemSnapshot) {
        // External, online, and the port says the cable is in — CG ghosts and the
        // headless phantom must not get channels (hardware.md, cable storms).
        var live: [DisplayIdentity: DisplayState] = [:]
        for display in snapshot.displays
        where display.isOnline && !display.identity.isBuiltin && display.cablePresent != false {
            live[display.identity] = display
        }
        for identity in channels.keys where live[identity] == nil {
            channels[identity] = nil
            supports[identity] = nil
            capabilityReads[identity]?.cancel()
            capabilityReads[identity] = nil
        }
        for (identity, display) in live where channels[identity] == nil {
            guard let transport = provider.transport(for: display) else { continue }
            let channel = DDCChannel(transport: transport, label: "ddc-\(display.id)", timing: timing)
            channels[identity] = channel
            if screensAsleep {
                Task { await channel.setPaused(true) }
            }
            readCapabilities(identity: identity, channel: channel)
        }
    }

    private func readCapabilities(identity: DisplayIdentity, channel: DDCChannel) {
        capabilityReads[identity]?.cancel()
        capabilityReads[identity] = Task { @MainActor [weak self] in
            guard let self else { return }
            // A bus error keeps the previous field (a wake re-read must not erase a
            // known capability); «unsupported» is an answer and clears it.
            var support = self.supports[identity] ?? DDCSupport()
            switch await Self.read(VCPCode.brightness, on: channel) {
            case let .value(value): support.brightness = value
            case .unsupported: support.brightness = nil
            case .failed: break
            }
            switch await Self.read(VCPCode.volume, on: channel) {
            case let .value(value): support.volume = value
            case .unsupported: support.volume = nil
            case .failed: break
            }
            switch await Self.read(VCPCode.mute, on: channel) {
            case let .value(value): support.mute = value.current == 1  // 1 mute, 2 unmute
            case .unsupported: support.mute = nil
            case .failed: break
            }

            guard !Task.isCancelled, self.channels[identity] === channel else { return }
            self.supports[identity] = support
            self.onSupportChanged?(identity)
        }
    }

    private enum ReadOutcome {
        case value(DDCValue)
        case unsupported
        case failed
    }

    private static func read(_ vcp: VCPCode, on channel: DDCChannel) async -> ReadOutcome {
        do {
            return .value(try await channel.read(vcp.rawValue))
        } catch let error as DDCError {
            if case .unsupportedFeature = error { return .unsupported }
            return .failed
        } catch {
            return .failed
        }
    }
}
