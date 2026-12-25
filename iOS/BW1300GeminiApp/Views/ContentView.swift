import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var vm: BridgeViewModel

    var body: some View {
        TabView(selection: $vm.selectedTab) {
            GlassesSyncView()
                .tabItem {
                    Label("眼鏡同步", systemImage: "eyeglasses")
                }
                .tag(AppTab.sync)

            GeminiGalleryView()
                .tabItem {
                    Label("Gemini 照片", systemImage: "sparkles")
                }
                .tag(AppTab.gallery)

            SettingsView()
                .tabItem {
                    Label("設定", systemImage: "gearshape")
                }
                .tag(AppTab.settings)
        }
    }
}
