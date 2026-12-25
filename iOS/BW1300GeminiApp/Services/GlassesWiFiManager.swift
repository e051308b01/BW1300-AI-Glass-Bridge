import Foundation
import NetworkExtension
import BW1300SharedCore

enum GlassesWiFiError: Error, LocalizedError {
    case missingPassphrase
    case userDenied
    case hotspotEntitlementRequired(String)
    case joinFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingPassphrase:
            return "尚未在「設定」儲存眼鏡 Wi-Fi 密碼。"
        case .userDenied:
            return "你已取消加入眼鏡 Wi-Fi。"
        case .hotspotEntitlementRequired(let ssid):
            return "目前的簽章尚未啟用 HotspotConfiguration 權限（免費開發者帳號不支援自動切換 Wi-Fi）。請手動到 iOS「設定 → Wi-Fi」連上「\(ssid)」後返回 App。"
        case .joinFailed(let detail):
            return "無法加入眼鏡 Wi-Fi：\(detail)"
        }
    }
}

/// iOS Wi-Fi AP adapter using `NEHotspotConfigurationManager` with graceful fallback
/// when signing without the paid HotspotConfiguration entitlement.
@MainActor
final class GlassesWiFiManager: ObservableObject, BWWiFiAdapter {
    @Published var activeGlassesSSID: String?
    @Published var statusText = "尚未連線眼鏡 Wi-Fi"

    func requestJoinGlasses(ssid: String) async throws {
        guard let passphrase = KeychainStore.read(
            service: KeychainSecretKey.wifiService,
            account: KeychainSecretKey.wifiAccount
        ) else {
            throw GlassesWiFiError.missingPassphrase
        }

        statusText = "正在要求 iOS 加入眼鏡 Wi-Fi（\(ssid)）..."
        let configuration = NEHotspotConfiguration(ssid: ssid, passphrase: passphrase, isWEP: false)
        configuration.joinOnce = true

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            NEHotspotConfigurationManager.shared.apply(configuration) { error in
                if let nsError = error as NSError? {
                    if nsError.domain == NEHotspotConfigurationErrorDomain {
                        let code = NEHotspotConfigurationError(rawValue: nsError.code)
                        if code == .alreadyAssociated {
                            cont.resume()
                            return
                        }
                        if code == .userDenied {
                            cont.resume(throwing: GlassesWiFiError.userDenied)
                            return
                        }
                        if code == .invalid || code == .internal {
                            cont.resume(throwing: GlassesWiFiError.hotspotEntitlementRequired(ssid))
                            return
                        }
                    }
                    cont.resume(throwing: GlassesWiFiError.joinFailed(nsError.localizedDescription))
                } else {
                    cont.resume()
                }
            }
        }

        activeGlassesSSID = ssid
        statusText = "已連上眼鏡 Wi-Fi：\(ssid)"
    }

    func requestLeaveGlasses(ssid: String) async throws {
        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
        if activeGlassesSSID == ssid {
            activeGlassesSSID = nil
        }
        statusText = "已中斷眼鏡 Wi-Fi（系統將恢復原本網路／5G）"
    }
}
