import SwiftUI
import UIKit

/// Pure Apple first-party semantic design tokens — automatically adapts to Light & Dark mode
/// while keeping a light, airy, uncluttered iOS native feel.
enum BWTheme {
    static let bgPrimary = Color(.systemGroupedBackground)
    static let surface = Color(.secondarySystemGroupedBackground)
    static let surfaceElevated = Color(.tertiarySystemGroupedBackground)
    static let stroke = Color(.separator).opacity(0.35)
    static let strokeHighlight = Color(.separator).opacity(0.55)

    static let accent = Color.accentColor
    static let gold = Color.orange
    static let goldSoft = Color.orange
    static let goldSurface = Color.orange.opacity(0.10)

    static let emerald = Color.green
    static let emeraldSurface = Color.green.opacity(0.10)

    static let indigo = Color.indigo
    static let indigoSurface = Color.indigo.opacity(0.10)

    static let textPrimary = Color(.label)
    static let textSecondary = Color(.secondaryLabel)
    static let textMuted = Color(.tertiaryLabel)
}

struct ContentView: View {
    @EnvironmentObject private var vm: BridgeViewModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: $vm.selectedTab) {
            GlassesSyncView()
                .tabItem {
                    Label("視界", systemImage: "sunglasses.fill")
                }
                .tag(AppTab.sync)

            VIVEEPetTabView()
                .tabItem {
                    Label("夥伴", systemImage: "face.smiling")
                }
                .tag(AppTab.pet)

            GeminiGalleryView()
                .tabItem {
                    Label("紀錄", systemImage: "rectangle.stack")
                }
                .tag(AppTab.gallery)

            SettingsView()
                .tabItem {
                    Label("設定", systemImage: "gearshape")
                }
                .tag(AppTab.settings)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                Task { await vm.handleAppBecameActive() }
            case .background:
                vm.handleAppEnteredBackground()
            default:
                break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
            vm.handleAppWillTerminate()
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
        .fullScreenCover(isPresented: $vm.showRTSPLivePreview) {
            GlassesRTSPLivePreviewView()
                .environmentObject(vm)
        }
        .fullScreenCover(isPresented: $vm.showExplorerMap) {
            ExplorerMapSheetView()
                .environmentObject(vm)
        }
    }
}
