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

struct LazyTabView<Content: View>: View {
    let build: () -> Content
    @State private var loaded = false
    var body: some View {
        Group {
            if loaded { build() } else { Color(.systemGroupedBackground) }
        }
        .onAppear { loaded = true }
    }
}

struct ContentView: View {
    @EnvironmentObject private var vm: BridgeViewModel
    @Environment(\.scenePhase) private var scenePhase

    private func tabButton(_ tab: AppTab, _ title: String, _ icon: String) -> some View {
        Button {
            vm.selectedTab = tab
        } label: {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.system(size: 20))
                Text(title).font(.caption2)
            }
            .foregroundStyle(vm.selectedTab == tab ? Color.accentColor : Color.secondary)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch vm.selectedTab {
                case .sync: GlassesSyncView()
                case .pet: LazyTabView { VIVEEPetTabView() }
                case .gallery: LazyTabView { GeminiGalleryView() }
                case .settings: LazyTabView { SettingsView() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack {
                tabButton(.sync, "視界", "sunglasses.fill")
                tabButton(.pet, "Javis", "circle.circle")
                tabButton(.gallery, "紀錄", "rectangle.stack")
                tabButton(.settings, "設定", "gearshape")
            }
            .padding(.top, 8)
            .padding(.bottom, 4)
            .background(.ultraThinMaterial)
        }
        .task {
            var tick = 0
            while !Task.isCancelled {
                tick += 1
                print("[heartbeat] \(tick) \(Date()) tab=\(vm.selectedTab) voice=\(vm.showVoiceAssistant) cam=\(vm.showQuickCamera) interp=\(vm.showInterpreter) rtsp=\(vm.showRTSPLivePreview) map=\(vm.showExplorerMap)")
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            print("[t] scenePhase \(phase) \(Date())")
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
