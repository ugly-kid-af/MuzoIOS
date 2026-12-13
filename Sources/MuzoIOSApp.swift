import SwiftUI

@main
struct MuzoIOSApp: App {
    @StateObject private var player = AudioPlayerManager.shared
    @StateObject private var library = LibraryStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(player)
                .environmentObject(library)
        }
    }
}
