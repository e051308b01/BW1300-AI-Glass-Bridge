import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var vm: BridgeViewModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: $vm.selectedTab) {
            GlassesSyncView()
                .tabItem {
                    Label("眼鏡", systemImage: "eyeglasses")
                }
                .tag(AppTab.sync)

            GeminiGalleryView()
                .tabItem {
                    Label("Gemini", systemImage: "sparkles")
                }
                .tag(AppTab.gallery)

            SettingsView()
                .tabItem {
                    Label("設定", systemImage: "gearshape")
                }
                .tag(AppTab.settings)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await vm.handleAppBecameActive() }
            }
        }
        .task {
            await vm.handleAppBecameActive()
        }
        .sheet(isPresented: $vm.showVoiceAssistant) {
            VoiceGeminiSheetView()
                .environmentObject(vm)
        }
        .fullScreenCover(isPresented: $vm.showQuickCamera) {
            QuickCameraPicker { jpegData in
                Task { await vm.handleQuickCameraPhoto(jpegData) }
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $vm.showInterpreter) {
            SimultaneousInterpreterSheetView()
                .environmentObject(vm)
        }
    }
}
