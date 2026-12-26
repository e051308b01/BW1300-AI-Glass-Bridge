import SwiftUI

/// Flagship dark-titanium & warm-gold wearable design system shared across all iOS views.
enum BWTheme {
    static let bgPrimary = Color(red: 0.043, green: 0.047, blue: 0.059)
    static let surface = Color(red: 0.086, green: 0.094, blue: 0.114)
    static let surfaceElevated = Color(red: 0.122, green: 0.133, blue: 0.161)
    static let stroke = Color.white.opacity(0.085)
    static let strokeHighlight = Color.white.opacity(0.16)

    static let gold = Color(red: 0.89, green: 0.67, blue: 0.17)
    static let goldSoft = Color(red: 0.96, green: 0.82, blue: 0.45)
    static let goldSurface = Color(red: 0.18, green: 0.155, blue: 0.075)

    static let emerald = Color(red: 0.16, green: 0.78, blue: 0.52)
    static let emeraldSurface = Color(red: 0.065, green: 0.165, blue: 0.135)

    static let indigo = Color(red: 0.45, green: 0.51, blue: 1.0)
    static let indigoSurface = Color(red: 0.095, green: 0.105, blue: 0.195)

    static let textPrimary = Color.white.opacity(0.95)
    static let textSecondary = Color.white.opacity(0.60)
    static let textMuted = Color.white.opacity(0.38)
}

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

            VIVEEPetTabView()
                .tabItem {
                    Label("夥伴", systemImage: "face.smiling.inverse")
                }
                .tag(AppTab.pet)

            GeminiGalleryView()
                .tabItem {
                    Label("紀錄", systemImage: "sparkles.rectangle.stack")
                }
                .tag(AppTab.gallery)

            SettingsView()
                .tabItem {
                    Label("設定", systemImage: "slider.horizontal.3")
                }
                .tag(AppTab.settings)
        }
        .tint(BWTheme.gold)
        .preferredColorScheme(.dark)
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
