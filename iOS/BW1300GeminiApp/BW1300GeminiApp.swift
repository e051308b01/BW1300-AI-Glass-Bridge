import SwiftUI

@main
struct BW1300GeminiApp: App {
    @StateObject private var viewModel = BridgeViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(viewModel)
        }
    }
}
