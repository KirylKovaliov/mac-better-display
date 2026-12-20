import Foundation
import Observation

/// Single app state object: creates DisplayCore services, subscribes to their events
/// and exposes state to the views. Services are wired up starting from phase 1
/// (docs/phases/01-inventory-and-spikes.md).
@MainActor
@Observable
final class AppModel {
    init() {}
}
