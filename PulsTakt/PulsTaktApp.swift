import SwiftUI

@main
struct PulsTaktApp: App {
    @State private var modell = LaufModell()

    var body: some Scene {
        WindowGroup {
            ContentView(modell: modell)
        }
    }
}
