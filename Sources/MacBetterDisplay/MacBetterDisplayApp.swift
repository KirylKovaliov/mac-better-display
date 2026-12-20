import SwiftUI

@main
struct MacBetterDisplayApp: App {
    @State private var store = DisplayStore()

    var body: some Scene {
        MenuBarExtra("Дисплеи", systemImage: "display.2") {
            DisplayListView(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}
