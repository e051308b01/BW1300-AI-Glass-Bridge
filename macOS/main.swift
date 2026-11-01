import AppKit
import Security
import Foundation
import Combine

import SwiftUI
import CoreBluetooth
import CoreLocation
import CoreWLAN

@MainActor
final class ScanModel: NSObject, ObservableObject,
                       CLLocationManagerDelegate {
    @Published var authorization = "尚未確認"
    @Published var result = "尚未掃描"

    @Published var joinStatus = "尚未嘗試連線"
    private var cachedNetwork: CWNetwork?
    private var cachedAt: Date?

    @Published var busy = false

    private let location = CLLocationManager()
    private let target = "DH-wI-b294"

    override init() {
        super.init()
        location.delegate = self
        refreshAuthorization()
    }

    private var permitted: Bool {
        let s = location.authorizationStatus
        return s == .authorizedAlways
    }

    func refreshAuthorization() {
        switch location.authorizationStatus {
        case .authorizedAlways:
            authorization = "已授權"
        case .notDetermined:
            authorization = "尚未決定"
        case .denied:
            authorization = "已拒絕，請至系統設定調整"
        case .restricted:
            authorization = "系統限制"
        @unknown default:
            authorization = "未知"
        }
    }

    func requestPermission() {
        if location.authorizationStatus == .notDetermined {
            location.requestAlwaysAuthorization()
        } else {
            refreshAuthorization()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(
        _ manager: CLLocationManager
    ) {
        Task { @MainActor in
            self.refreshAuthorization()
        }
    }


    func joinTarget() {
        refreshAuthorization()
        guard permitted && !busy else {
            joinStatus = "HOLD_LOCATION_OR_BUSY"
            return
        }

        guard let cached = cachedNetwork,
              let timestamp = cachedAt else {
            joinStatus = "HOLD_SCAN_FIRST"
            return
        }

        let age = Date().timeIntervalSince(timestamp)
        guard age >= 0 && age <= 30 else {
            cachedNetwork = nil
            cachedAt = nil
            joinStatus = "HOLD_SCAN_EXPIRED"
            return
        }

        cachedNetwork = nil
        cachedAt = nil
        busy = true
        joinStatus = "使用已掃描的眼鏡 AP 連線"

        let networkForJoin = cached
        let ssid = target

        DispatchQueue.global(qos: .userInitiated).async {
            var outcome = "HOLD_TARGET_NOT_VISIBLE"
            var scanLog: [String] = []

            if let wifi = CWWiFiClient.shared().interface() {
                do {
                    let selected: CWNetwork? = networkForJoin

                    if let network = selected {
                        // Single association attempt, using reference
                        // hardware password. No password guessing.
                        do {
                            try wifi.associate(
                                to: network,
                                password: try BW1300WiFiKeychainCredential.read()
                            )

                            var confirmed = false
                            for _ in 0..<12 {
                                if wifi.ssid() == ssid {
                                    confirmed = true
                                    break
                                }
                                Thread.sleep(forTimeInterval: 0.5)
                            }

                            if confirmed {
                                var ip = "NONE"
                                var routeText = ""
                                var direct = false
                                var stillAssociated = false

                                func command(_ args: [String]) -> String {
                                    let task = Process()
                                    task.executableURL = URL(fileURLWithPath: args[0])
                                    task.arguments = Array(args.dropFirst())
                                    let output = Pipe()
                                    task.standardOutput = output
                                    task.standardError = Pipe()
                                    do {
                                        try task.run()
                                        let data = output.fileHandleForReading.readDataToEndOfFile()
                                        task.waitUntilExit()
                                        return String(data: data, encoding: .utf8) ?? ""
                                    } catch {
                                        return ""
                                    }
                                }

                                for _ in 0..<12 {
                                    stillAssociated = wifi.ssid() == ssid
                                    ip = command([
                                        "/usr/sbin/ipconfig", "getifaddr", "en0"
                                    ]).trimmingCharacters(in: .whitespacesAndNewlines)

                                    routeText = command([
                                        "/sbin/route", "-n", "get", "192.168.169.1"
                                    ])

                                    let lines = routeText.components(separatedBy: .newlines)
                                    let iface = lines.first {
                                        $0.trimmingCharacters(in: .whitespaces).hasPrefix("interface:")
                                    }?.contains("en0") ?? false

                                    let viaGateway = lines.contains {
                                        $0.trimmingCharacters(in: .whitespaces).hasPrefix("gateway:")
                                    }

                                    let gatewayFlag = lines.first {
                                        $0.trimmingCharacters(in: .whitespaces).hasPrefix("flags:")
                                    }?.contains("GATEWAY") ?? true

                                    direct = iface && !viaGateway && !gatewayFlag

                                    if stillAssociated && !ip.isEmpty && direct {
                                        break
                                    }
                                    Thread.sleep(forTimeInterval: 0.5)
                                }

                                let associated = stillAssociated ? "YES" : "NO"
                                let ipReady = (!ip.isEmpty && ip != "NONE") ? "YES" : "NO"
                                let routeReady = direct ? "YES" : "NO"
                                let success = stillAssociated && ipReady == "YES" && direct

                                outcome =
                                    "WIFI_ASSOCIATED=" + associated +
                                    "\nIP_READY=" + ipReady +
                                    "\nMAC_IP=" + (ip.isEmpty ? "NONE" : ip) +
                                    "\nMEDIA_ROUTE_DIRECT=" + routeReady +
                                    "\nNETWORK_READY=" + (success ? "PASS" : "HOLD")
                            } else {
                                outcome = "HOLD_ASSOCIATION_NOT_CONFIRMED"
                            }
                        } catch {
                            let e = error as NSError
                            outcome = "HOLD_ASSOCIATION_ERROR" +
                                "\nDOMAIN=" + e.domain +
                                "\nCODE=" + String(e.code)
                        }
                    }
                } catch {
                    let e = error as NSError
                    outcome = "HOLD_SCAN_ERROR" +
                        "\nDOMAIN=" + e.domain +
                        "\nCODE=" + String(e.code)
                }
            } else {
                outcome = "HOLD_NO_WIFI_INTERFACE"
            }

            let finalOutcome = outcome +
                (scanLog.isEmpty ? "" : "\\n" + scanLog.joined(separator: "\n"))
            Task { @MainActor in
                self.joinStatus = finalOutcome
                self.busy = false
            }
        }
    }

    func scan() {
        cachedNetwork = nil
        cachedAt = nil
        refreshAuthorization()
        guard permitted else {
            result = "HOLD_LOCATION_PERMISSION"
            return
        }
        guard !busy else { return }

        busy = true
        result = "掃描中"

        let target = self.target
        DispatchQueue.global(qos: .userInitiated).async {
            var message = "HOLD_UNKNOWN"
            var selectedNetworkForCache: CWNetwork?

            if let wifi = CWWiFiClient.shared().interface() {
                do {
                    let items = try wifi.scanForNetworks(
                        withSSID: Data(target.utf8)
                    )
                    let selected = items.first {
                        $0.ssid == target ||
                        $0.ssidData == Data(target.utf8)
                    }
                    let matched = selected != nil
                    selectedNetworkForCache = selected

                    let hidden = items.filter {
                        $0.ssid == nil && $0.ssidData == nil
                    }.count

                    if matched {
                        message = "PASS_TARGET_VISIBLE"
                    } else {
                        message = "HOLD_NOT_CONFIRMED"
                    }

                    message +=
                        "\n掃描結果數量：" + String(items.count) +
                        "\nSSID 被遮蔽數量：" + String(hidden)

                } catch {
                    let e = error as NSError
                    message = "HOLD_SCAN_ERROR" +
                        "\nDomain: " + e.domain +
                        "\nCode: " + String(e.code)
                }
            } else {
                message = "HOLD_NO_WIFI_INTERFACE"
            }

            let finalMessage = message
            let finalNetwork = selectedNetworkForCache
            Task { @MainActor in
                self.cachedNetwork = finalNetwork
                self.cachedAt = finalNetwork == nil ? nil : Date()
                self.result = finalMessage
                self.busy = false
            }
        }
    }
}

struct ContentView: View {
    @StateObject private var apBridge = BW1300APBridge()
    @StateObject private var wifiReturn = BW1300WiFiReturn()

    @StateObject private var photoList = BW1300PhotoListModel()

    private var photoPanel: some View {
        BW1300PhotoManagerPanel(
            photoList: photoList,
            onGlasses: wifiReturn.isOnGlasses
        )
    }

    @State private var showWiFiManagement = false
    @State private var showAdvancedDiagnostics = false
    @StateObject private var battery = BW1300BatteryReader()
    @StateObject private var model = ScanModel()

    var body: some View {
        ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 18) {
            Text("BW1300 Wi-Fi Diagnostic")
                .font(.title.bold())
            HStack(spacing: 8) {
                Text("v" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"))
                Text("Build " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"))
                Text("R6-E17F5G")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            Text("管理眼鏡照片與影片；不刪除眼鏡原始檔")
                .foregroundStyle(.secondary)

            Divider()

            HStack(alignment: .center, spacing: 12) {
                Text("定位服務：" + model.authorization)
                Spacer()
                if model.authorization.contains("已授權") {
                    Label("已授權", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Button("請求定位權限") {
                        model.requestPermission()
                    }
                }
            }

            HStack(spacing: 10) {
                Text("眼鏡電池")
                Spacer()
                if let level = Int(battery.percentText.replacingOccurrences(of: "%", with: "")) {
                    Image(systemName:
                        level >= 88 ? "battery.100percent" :
                        level >= 63 ? "battery.75percent" :
                        level >= 38 ? "battery.50percent" :
                        level >= 13 ? "battery.25percent" :
                        "battery.0percent"
                    )
                    .foregroundStyle(.green)
                } else {
                    Image(systemName: "battery.0percent")
                        .foregroundStyle(.secondary)
                }
                Text(battery.percentText)
                Button("檢查眼鏡電池") {
                battery.start()
                }
                .disabled(battery.busy)
            }





            VStack(alignment: .leading, spacing: 8) {
                Button {
                    showWiFiManagement.toggle()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: showWiFiManagement ? "chevron.down" : "chevron.right")
                            .foregroundStyle(.secondary)
                        Text("Wi-Fi 連線管理")
                            .font(.headline)
                        Spacer(minLength: 0)
                    Text(wifiReturn.networkStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showWiFiManagement {
            Text("目標 SSID")
                .font(.headline)
            Text("DH-wI-b294")
                .font(.title3.monospaced())

            VStack(alignment: .leading, spacing: 10) {

                HStack {
                    Text("目前網路")
                    Spacer()
                    Text(wifiReturn.networkStatus)
                }

                HStack {
                    Text("IP 位址")
                    Spacer()
                    Text(wifiReturn.ipAddress)
                }

                HStack {
                    Text("DHCP 路由器")
                    Spacer()
                    Text(wifiReturn.router)
                }

                Divider()

                Text("返回的家中 Wi-Fi")
                    .font(.subheadline)

                TextField(
                    "家中 Wi-Fi 名稱（SSID）",
                    text: $wifiReturn.homeSSID
                )
                .textFieldStyle(.roundedBorder)

                HStack {
                    Button("儲存家中 Wi-Fi") {
                        wifiReturn.saveHome()
                    }

                    Button("記錄目前 Wi-Fi") {
                        wifiReturn.captureHome()
                    }
                }

                Button("中斷眼鏡 Wi-Fi，返回家中 Wi-Fi") {
                    wifiReturn.returnHome()
                }
                .disabled(
                    wifiReturn.isSwitching ||
                    !wifiReturn.isOnGlasses
                )

                Text(wifiReturn.returnStatus)
                    .font(.caption)
                    .textSelection(.enabled)

                Text("每 2 秒自動更新連線狀態")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .background(
                .quaternary.opacity(0.3),
                in: RoundedRectangle(cornerRadius: 12)
            )

                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onAppear {
                wifiReturn.refresh()
            }
            .onReceive(
                Timer.publish(
                    every: 2,
                    on: .main,
                    in: .common
                ).autoconnect()
            ) { _ in
                wifiReturn.refresh()
            }



            VStack(alignment: .leading, spacing: 8) {
                Text("眼鏡 Wi-Fi 整合連線")
                    .font(.headline)

                Button("啟動並尋找眼鏡 Wi-Fi") {
                    apBridge.start()
                }
                .disabled(apBridge.busy)

                Text(apBridge.status)
                    .font(.subheadline)

                Text(apBridge.details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .padding(14)
            .background(
                .quaternary.opacity(0.3),
                in: RoundedRectangle(cornerRadius: 12)
            )
            .confirmationDialog(
                "加入眼鏡 Wi-Fi？",
                isPresented: $apBridge.askJoin
            ) {
                Button("加入 DH-wI-b294") {
                    apBridge.joinOnce()
                }
                Button("取消", role: .cancel) {
                    apBridge.cancel()
                }
            } message: {
                Text("加入眼鏡 Wi-Fi 可能暫時中斷 Mac 原有網路。")
            }


photoPanel






            VStack(alignment: .leading, spacing: 8) {
                Button {
                    showAdvancedDiagnostics.toggle()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: showAdvancedDiagnostics ? "chevron.down" : "chevron.right")
                            .foregroundStyle(.secondary)
                        Text("進階診斷：電池詳情與連線紀錄")
                            .font(.headline)
                        Spacer(minLength: 0)

                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showAdvancedDiagnostics {
            VStack(alignment: .leading, spacing: 8) {
                Label("眼鏡電池驗證", systemImage: "battery.unknown")
                    .font(.headline)

                HStack {
                    Text("電池電量")
                    Spacer()
                    if let level = Int(
                        battery.percentText.replacingOccurrences(
                            of: "%", with: ""
                        )
                    ) {
                        Image(systemName:
                            level >= 88 ? "battery.100percent" :
                            level >= 63 ? "battery.75percent" :
                            level >= 38 ? "battery.50percent" :
                            level >= 13 ? "battery.25percent" :
                            "battery.0percent"
                        )
                        .foregroundStyle(.green)
                    } else {
                        Image(systemName: "battery.0percent")
                            .foregroundStyle(.secondary)
                    }
                    Text(battery.percentText)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Text("標準 BLE 2A19")
                    Spacer()
                    Text("無有效數值")
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Text("私有事件 0x53")
                    Spacer()
                    Text("待交叉驗證")
                        .foregroundStyle(.secondary)
                }



                Text("BLE：" + battery.statusText)
                Text("原始回應：" + battery.rawText)
                Text("充電旗標：" + battery.chargingText)
                Text("檢查時間：" + battery.checkedAt)

                Text("電量按需讀取；充電旗標仍待原廠交叉驗證。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .background(
                .quaternary.opacity(0.3),
                in: RoundedRectangle(cornerRadius: 12)
            )




            Text("掃描結果")
                .font(.headline)

            Text("連線結果")
                .font(.headline)
            Text(model.joinStatus)
                .textSelection(.enabled)

            Text(model.result)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity,
                       alignment: .leading)
                .padding()
                .background(.quaternary.opacity(0.3),
                            in: RoundedRectangle(cornerRadius: 10))

                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer()

            Text("媒體讀取與下載不會刪除眼鏡原始檔")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scrollIndicators(.visible)
    }
}

@main
struct DiagnosticApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}


final class BW1300BatteryReader: NSObject, ObservableObject,
    CBCentralManagerDelegate, CBPeripheralDelegate {

    @Published var busy = false
    @Published var percentText = "未知"
    @Published var statusText = "尚未檢查"
    @Published var rawText = "尚無資料"
    @Published var chargingText = "未驗證"
    @Published var checkedAt = "尚未檢查"

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var timer: Timer?
    private var commandSent = false

    private let target = "BW1300-0278"
    private let serviceUUID = CBUUID(string: "AA12")
    private let writeUUID = CBUUID(string: "AA13")
    private let notifyUUID = CBUUID(string: "AA14")

    func start() {
        guard !busy else { return }

        busy = true
        commandSent = false
        peripheral = nil
        writeCharacteristic = nil

        percentText = "未知"
        rawText = "等待 BLE 回應"
        chargingText = "未驗證"
        checkedAt = "尚未取得"
        statusText = "初始化藍牙"

        timer?.invalidate()
        timer = Timer.scheduledTimer(
            withTimeInterval: 30,
            repeats: false
        ) { [weak self] _ in
            self?.finish("HOLD_TIMEOUT")
        }

        // Bluetooth starts only after the user presses the button.
        central = CBCentralManager(delegate: self, queue: .main)
    }

    private func finish(_ status: String) {
        guard busy else { return }

        busy = false
        statusText = status
        timer?.invalidate()
        timer = nil

        central?.stopScan()
        if let device = peripheral {
            central?.cancelPeripheralConnection(device)
        }
    }

    func centralManagerDidUpdateState(_ manager: CBCentralManager) {
        guard busy else { return }

        switch manager.state {
        case .poweredOn:
            statusText = "搜尋 BW1300-0278"
            manager.scanForPeripherals(withServices: nil)
        case .unauthorized:
            finish("HOLD_BLUETOOTH_PERMISSION")
        case .poweredOff:
            finish("HOLD_BLUETOOTH_POWER_OFF")
        case .unsupported:
            finish("HOLD_BLUETOOTH_UNSUPPORTED")
        default:
            statusText = "等待藍牙初始化"
        }
    }

    func centralManager(
        _ manager: CBCentralManager,
        didDiscover device: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard busy, peripheral == nil else { return }

        let name = (
            advertisementData[CBAdvertisementDataLocalNameKey] as? String
        ) ?? device.name ?? ""

        guard name.lowercased().contains(target.lowercased()) else {
            return
        }

        manager.stopScan()
        peripheral = device
        statusText = "已找到眼鏡，正在連線"
        manager.connect(device)
    }

    func centralManager(
        _ manager: CBCentralManager,
        didConnect device: CBPeripheral
    ) {
        guard busy else { return }

        device.delegate = self
        statusText = "BLE 已連線，探索電池通道"
        device.discoverServices([serviceUUID])
    }

    func centralManager(
        _ manager: CBCentralManager,
        didFailToConnect device: CBPeripheral,
        error: Error?
    ) {
        finish("HOLD_CONNECTION_FAILED: " +
            (error?.localizedDescription ?? "UNKNOWN"))
    }

    func centralManager(
        _ manager: CBCentralManager,
        didDisconnectPeripheral device: CBPeripheral,
        error: Error?
    ) {
        if busy {
            finish("HOLD_UNEXPECTED_DISCONNECT")
        }
    }

    func peripheral(
        _ device: CBPeripheral,
        didDiscoverServices error: Error?
    ) {
        guard busy else { return }

        if let error = error {
            finish("HOLD_SERVICE_ERROR: " + error.localizedDescription)
            return
        }

        guard let service = device.services?.first(where: {
            $0.uuid == serviceUUID
        }) else {
            finish("HOLD_AA12_NOT_FOUND")
            return
        }

        device.discoverCharacteristics(
            [writeUUID, notifyUUID],
            for: service
        )
    }

    func peripheral(
        _ device: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        guard busy else { return }

        if let error = error {
            finish("HOLD_CHARACTERISTIC_ERROR: " +
                error.localizedDescription)
            return
        }

        guard let chars = service.characteristics,
              let writable = chars.first(where: {
                  $0.uuid == writeUUID
              }),
              let notifying = chars.first(where: {
                  $0.uuid == notifyUUID
              }) else {
            finish("HOLD_BATTERY_GATT_UNAVAILABLE")
            return
        }

        writeCharacteristic = writable
        statusText = "啟用 AA14 回應監聽"
        device.setNotifyValue(true, for: notifying)
    }

    func peripheral(
        _ device: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard busy, characteristic.uuid == notifyUUID else { return }

        if let error = error {
            finish("HOLD_NOTIFY_ERROR: " + error.localizedDescription)
            return
        }

        guard characteristic.isNotifying,
              let writable = writeCharacteristic,
              !commandSent else {
            finish("HOLD_NOTIFY_UNAVAILABLE")
            return
        }

        // Exactly one 0x17 battery query.
        commandSent = true
        statusText = "電池查詢已發送，等待 0x17"

        let request = Data([
            0xAB, 0x55, 0x00, 0x03, 0x17, 0x00, 0x17
        ])

        device.writeValue(
            request,
            for: writable,
            type: .withResponse
        )
    }

    func peripheral(
        _ device: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard busy, characteristic.uuid == writeUUID else { return }

        if let error = error {
            finish("HOLD_GATT_WRITE_ERROR: " +
                error.localizedDescription)
        }
    }

    func peripheral(
        _ device: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard busy,
              characteristic.uuid == notifyUUID,
              error == nil,
              let data = characteristic.value else { return }

        let bytes = [UInt8](data)

        guard bytes.count >= 6,
              bytes[0] == 0xAC,
              bytes[1] == 0x55 else { return }

        let length = (Int(bytes[2]) << 8) | Int(bytes[3])
        let payload = Array(bytes[5..<(bytes.count - 1)])

        let checksum = (
            Int(bytes[4]) +
            payload.reduce(0) { $0 + Int($1) }
        ) & 0xFF

        guard length == payload.count + 2,
              checksum == Int(bytes[bytes.count - 1]),
              bytes[4] == 0x17 else { return }

        rawText = payload.map {
            String(format: "%02X", $0)
        }.joined(separator: " ")

        guard payload.count == 3 else {
            finish("HOLD_BATTERY_PAYLOAD_LENGTH")
            return
        }

        let tens = Int(payload[0] & 0x0F)
        let ones = Int(payload[1] & 0x0F)
        let percent = tens * 10 + ones

        guard ones <= 9,
              percent <= 100,
              payload[2] <= 1 else {
            finish("HOLD_BATTERY_FORMAT")
            return
        }

        percentText = String(percent) + "%"

        chargingText = payload[2] == 1
            ? "0x01（候選：充電中）"
            : "0x00（候選：未充電）"

        checkedAt = DateFormatter.localizedString(
            from: Date(),
            dateStyle: .none,
            timeStyle: .medium
        )

        finish("BATTERY_READ=PASS（已自動斷線）")
    }
}


final class BW1300APBridge: NSObject, ObservableObject,
    CBCentralManagerDelegate, CBPeripheralDelegate {

    @Published var busy = false
    @Published var status = "尚未啟動"
    @Published var details = "BLE 0x39 尚未發送"
    @Published var askJoin = false

    private let targetName = "BW1300-0278"
    private let targetSSID = "DH-wI-b294"

    private let serviceID = CBUUID(string: "AA12")
    private let writeID = CBUUID(string: "AA13")
    private let notifyID = CBUUID(string: "AA14")

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writable: CBCharacteristic?
    private var selectedNetwork: CWNetwork?
    private var sent = false
    private var receivedSSID = false
    private var timeout: Timer?

    func start() {
        guard !busy else { return }

        busy = true
        askJoin = false
        sent = false
        receivedSSID = false
        peripheral = nil
        writable = nil
        selectedNetwork = nil

        status = "正在搜尋 BW1300"
        details = "COMMAND_LIMIT=1\nWAITING_FOR_BLE"

        timeout?.invalidate()
        timeout = Timer.scheduledTimer(
            withTimeInterval: 100,
            repeats: false
        ) { [weak self] _ in
            self?.finish(
                "HOLD_TIMEOUT",
                "流程超時；沒有自動重試。"
            )
        }

        central = CBCentralManager(
            delegate: self,
            queue: .main
        )
    }

    private func finish(_ result: String, _ detail: String) {
        guard busy else { return }

        busy = false
        askJoin = false
        status = result
        details = detail

        timeout?.invalidate()
        timeout = nil

        central?.stopScan()

        if result == "PASS_NETWORK_CANDIDATE" {
            status = result + " | BLE HOLD 60s"
            details += "\nBLE_RETENTION_SECONDS=60"

            let heldDevice = peripheral

            DispatchQueue.main.asyncAfter(
                deadline: .now() + 60
            ) { [weak self] in
                guard let self = self,
                      let device = heldDevice else {
                    return
                }

                if device.state == .connected {
                    self.central?.cancelPeripheralConnection(device)
                }
            }

        } else if let device = peripheral,
                  device.state == .connected {
            central?.cancelPeripheralConnection(device)
        }
    }

    func cancel() {
        finish("CANCELLED", "使用者取消 Wi-Fi 連線。")
    }

    func centralManagerDidUpdateState(
        _ manager: CBCentralManager
    ) {
        guard busy else { return }

        switch manager.state {
        case .poweredOn:
            let connected = manager.retrieveConnectedPeripherals(
                withServices: [serviceID]
            )

            if let device = connected.first(where: {
                ($0.name ?? "").contains(targetName)
            }) {
                peripheral = device
                manager.connect(device)
            } else {
                manager.scanForPeripherals(
                    withServices: nil,
                    options: nil
                )
            }

        case .unauthorized:
            finish("HOLD_BLUETOOTH_PERMISSION", "藍牙未授權")

        case .poweredOff:
            finish("HOLD_BLUETOOTH_OFF", "藍牙未開啟")

        default:
            status = "等待藍牙初始化"
        }
    }

    func centralManager(
        _ manager: CBCentralManager,
        didDiscover device: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard busy, peripheral == nil else { return }

        let name = (
            advertisementData[
                CBAdvertisementDataLocalNameKey
            ] as? String
        ) ?? device.name ?? ""

        guard name.contains(targetName) else { return }

        peripheral = device
        manager.stopScan()
        status = "找到眼鏡，正在連線"
        manager.connect(device)
    }

    func centralManager(
        _ manager: CBCentralManager,
        didConnect device: CBPeripheral
    ) {
        guard busy else { return }

        status = "BLE 已連線，探索通道"
        device.delegate = self
        device.discoverServices([serviceID])
    }

    func centralManager(
        _ manager: CBCentralManager,
        didFailToConnect device: CBPeripheral,
        error: Error?
    ) {
        finish(
            "HOLD_BLE_CONNECTION",
            error?.localizedDescription ?? "UNKNOWN"
        )
    }

    func centralManager(
        _ manager: CBCentralManager,
        didDisconnectPeripheral device: CBPeripheral,
        error: Error?
    ) {
        if busy {
            finish(
                "HOLD_BLE_DISCONNECTED",
                error?.localizedDescription ?? "連線中斷"
            )
        }
    }

    func peripheral(
        _ device: CBPeripheral,
        didDiscoverServices error: Error?
    ) {
        guard busy else { return }

        guard error == nil,
              let service = device.services?.first(where: {
                  $0.uuid == serviceID
              }) else {
            finish("HOLD_SERVICE", "AA12 未找到")
            return
        }

        device.discoverCharacteristics(
            [writeID, notifyID],
            for: service
        )
    }

    func peripheral(
        _ device: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        guard busy else { return }

        guard error == nil,
              let chars = service.characteristics,
              let writeChar = chars.first(where: {
                  $0.uuid == writeID
              }),
              let notifyChar = chars.first(where: {
                  $0.uuid == notifyID
              }) else {
            finish("HOLD_CHARACTERISTICS", "AA13 或 AA14 缺失")
            return
        }

        writable = writeChar
        status = "訂閱 AA14 通知"
        device.setNotifyValue(true, for: notifyChar)
    }

    func peripheral(
        _ device: CBPeripheral,
        didUpdateNotificationStateFor char: CBCharacteristic,
        error: Error?
    ) {
        guard busy, char.uuid == notifyID else { return }

        guard error == nil,
              char.isNotifying,
              let writeChar = writable else {
            finish("HOLD_NOTIFY", "AA14 訂閱失敗")
            return
        }

        guard !sent else { return }
        sent = true

        let packet = Data([
            0xAB, 0x55, 0x00, 0x03,
            0x39, 0x30, 0x69
        ])

        status = "已發送 Wi-Fi 啟動要求"
        details = "BLE_COMMAND=0x39\nCOMMAND_COUNT=1"

        device.writeValue(
            packet,
            for: writeChar,
            type: .withResponse
        )
    }

    func peripheral(
        _ device: CBPeripheral,
        didWriteValueFor char: CBCharacteristic,
        error: Error?
    ) {
        guard busy, char.uuid == writeID else { return }

        if let error = error {
            finish(
                "HOLD_BLE_WRITE",
                error.localizedDescription
            )
        }
    }

    func peripheral(
        _ device: CBPeripheral,
        didUpdateValueFor char: CBCharacteristic,
        error: Error?
    ) {
        guard busy,
              char.uuid == notifyID,
              error == nil,
              let value = char.value else { return }

        let bytes = [UInt8](value)

        guard bytes.count >= 6,
              bytes[0] == 0xAC,
              bytes[1] == 0x55 else { return }

        let length = (Int(bytes[2]) << 8) | Int(bytes[3])
        let payload = Array(bytes[5..<(bytes.count - 1)])
        let check = (
            Int(bytes[4]) +
            payload.reduce(0) { $0 + Int($1) }
        ) & 255

        guard length == payload.count + 2,
              check == Int(bytes.last!) else { return }

        let command = bytes[4]

        if command == 0x39 {
            details = "OPEN_WIFI_ACK=YES\nWAITING_FOR_SSID"
        }

        if command == 0x25 && !receivedSSID {
            let name = String(
                bytes: payload,
                encoding: .utf8
            )?.trimmingCharacters(
                in: .controlCharacters
            ) ?? ""

            guard name == targetSSID else {
                finish(
                    "HOLD_SSID_MISMATCH",
                    "眼鏡回傳的 SSID 與目標不同。"
                )
                return
            }

            receivedSSID = true
            status = "SSID 已確認，等待 Wi-Fi 廣播"
            details = "SSID_MATCH=YES\nSCAN_STARTED=YES"
            scanWiFi()
        }
    }

    private func scanWiFi() {
        let ssid = targetSSID
        let wanted = Data(ssid.utf8)

        DispatchQueue.global(
            qos: .userInitiated
        ).async {
            guard let wifi = CWWiFiClient.shared().interface()
            else {
                DispatchQueue.main.async {
                    self.finish(
                        "HOLD_NO_WIFI_INTERFACE",
                        "無法取得 CoreWLAN 介面"
                    )
                }
                return
            }

            var selected: CWNetwork?
            var attempts = 0
            var lastError = ""

            for attempt in 1...12 {
                attempts = attempt

                do {
                    let networks = try wifi.scanForNetworks(
                        withSSID: wanted
                    )

                    selected = networks.first(where: {
                        $0.ssid == ssid ||
                        $0.ssidData == wanted
                    })

                    if selected != nil { break }

                } catch {
                    lastError = error.localizedDescription
                }

                if attempt < 12 {
                    Thread.sleep(forTimeInterval: 2)
                }
            }

            let result = selected
            let count = attempts
            let errorText = lastError

            DispatchQueue.main.async {
                guard self.busy else { return }

                if let network = result {
                    self.selectedNetwork = network
                    self.status = "找到眼鏡 Wi-Fi，等待確認"
                    self.details =
                        "PASS_TARGET_VISIBLE\n" +
                        "SCAN_ATTEMPTS=\(count)\n" +
                        "RSSI=\(network.rssiValue)\n" +
                        "CHANNEL=\(network.wlanChannel?.channelNumber ?? 0)"
                    self.askJoin = true
                } else {
                    self.finish(
                        "HOLD_AP_NOT_VISIBLE",
                        "SCAN_ATTEMPTS=\(count)\n" +
                        "ERROR=\(errorText)"
                    )
                }
            }
        }
    }

    func joinOnce() {
        guard busy,
              let network = selectedNetwork else {
            return
        }

        askJoin = false
        status = "正在連接眼鏡 Wi-Fi"
        details = "ASSOCIATION_ATTEMPTS_MAX=1"

        let ssid = targetSSID

        DispatchQueue.global(
            qos: .userInitiated
        ).async {
            guard let wifi = CWWiFiClient.shared().interface()
            else {
                DispatchQueue.main.async {
                    self.finish(
                        "HOLD_NO_WIFI_INTERFACE",
                        "連線階段無 Wi-Fi 介面"
                    )
                }
                return
            }

            func command(
                _ executable: String,
                _ arguments: [String]
            ) -> String {
                let process = Process()
                process.executableURL = URL(
                    fileURLWithPath: executable
                )
                process.arguments = arguments

                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = Pipe()

                do {
                    try process.run()
                    let output = pipe.fileHandleForReading
                        .readDataToEndOfFile()
                    process.waitUntilExit()
                    return String(
                        data: output,
                        encoding: .utf8
                    ) ?? ""
                } catch {
                    return ""
                }
            }

            var outcome = ""
            let wanted = Data(ssid.utf8)

            do {
                // Single association; no password guessing.
                try wifi.associate(
                    to: network,
                    password: try BW1300WiFiKeychainCredential.read()
                )

                var associated = false
                var ip = "NONE"

                for _ in 0..<20 {
                    associated =
                        wifi.ssid() == ssid ||
                        wifi.ssidData() == wanted

                    ip = command(
                        "/usr/sbin/ipconfig",
                        ["getifaddr", "en0"]
                    ).trimmingCharacters(
                        in: .whitespacesAndNewlines
                    )

                    if associated && !ip.isEmpty {
                        break
                    }

                    Thread.sleep(forTimeInterval: 0.5)
                }

                let dhcp = command(
                    "/usr/sbin/ipconfig",
                    ["getpacket", "en0"]
                )

                let routerLine = dhcp.components(
                    separatedBy: .newlines
                ).first(where: {
                    $0.contains("router (ip_mult)")
                }) ?? ""

                var router = "NONE"

                if let left = routerLine.firstIndex(of: "{"),
                   let right = routerLine.firstIndex(of: "}"),
                   left < right {
                    router = String(
                        routerLine[
                            routerLine.index(after: left)..<right
                        ]
                    )
                }

                let route = router == "NONE" ? "" : command(
                    "/sbin/route",
                    ["-n", "get", router]
                )

                let routeLines = route.components(
                    separatedBy: .newlines
                )

                let iface = routeLines.first(where: {
                    $0.trimmingCharacters(
                        in: .whitespaces
                    ).hasPrefix("interface:")
                }) ?? "NONE"

                let flags = routeLines.first(where: {
                    $0.trimmingCharacters(
                        in: .whitespaces
                    ).hasPrefix("flags:")
                }) ?? "NONE"

                let direct = iface.contains("en0") &&
                    !flags.contains("GATEWAY")

                let ipParts = ip.split(separator: ".")
                let routerParts = router.split(separator: ".")

                let subnetMatch =
                    ipParts.count == 4 &&
                    routerParts.count == 4 &&
                    Array(ipParts.prefix(3)) ==
                    Array(routerParts.prefix(3))

                let ready = associated &&
                    subnetMatch &&
                    direct &&
                    ip.hasPrefix("192.168.1.") &&
                    router == "192.168.1.254"

                outcome =
                    "WIFI_ASSOCIATED=\(associated)\n" +
                    "MAC_IP=\(ip)\n" +
                    "DHCP_ROUTER=\(router)\n" +
                    "ROUTE_INTERFACE=\(iface)\n" +
                    "ROUTE_FLAGS=\(flags)\n" +
                    "DIRECT_ROUTE=\(direct)\n" +
                    "NETWORK_READY=" +
                    (ready ? "PASS_CANDIDATE" : "HOLD")

            } catch {
                let e = error as NSError
                outcome =
                    "HOLD_ASSOCIATION_ERROR\n" +
                    "DOMAIN=\(e.domain)\n" +
                    "CODE=\(e.code)"
            }

            let finalResult = outcome

            DispatchQueue.main.async {
                let success = finalResult.contains(
                    "NETWORK_READY=PASS_CANDIDATE"
                )

                self.finish(
                    success
                        ? "PASS_NETWORK_CANDIDATE"
                        : "HOLD_NETWORK",
                    finalResult
                )
            }
        }
    }
}


final class BW1300WiFiReturn: ObservableObject {

    @Published var homeSSID: String =
        UserDefaults.standard.string(
            forKey: "bw1300.return.homeSSID"
        ) ?? ""

    @Published var networkStatus = "正在確認"
    @Published var ipAddress = "NONE"
    @Published var router = "NONE"
    @Published var returnStatus = "尚未切換"

    @Published var isOnGlasses = false
    @Published var isSwitching = false

    private var refreshing = false
    private var switchStarted: Date?

    private let targetSSID = "DH-wI-b294"

    private static func command(
        _ path: String,
        _ args: [String]
    ) -> (Int32, String) {

        let task = Process()
        task.executableURL = URL(
            fileURLWithPath: path
        )
        task.arguments = args

        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe

        do {
            try task.run()

            let data = pipe.fileHandleForReading
                .readDataToEndOfFile()

            task.waitUntilExit()

            let text = String(
                data: data,
                encoding: .utf8
            ) ?? ""

            return (
                task.terminationStatus,
                text
            )

        } catch {
            return (
                -1,
                error.localizedDescription
            )
        }
    }

    private static func dhcpRouter(
        _ packet: String
    ) -> String {

        guard let line = packet.components(
            separatedBy: .newlines
        ).first(where: {
            $0.contains("router (ip_mult)")
        }),
        let left = line.firstIndex(of: "{"),
        let right = line.firstIndex(of: "}"),
        left < right else {
            return "NONE"
        }

        return String(
            line[
                line.index(after: left)..<right
            ]
        )
    }

    // --------------------------------------------------
    // LIVE STATUS
    // --------------------------------------------------

    func refresh() {

        guard !refreshing else {
            return
        }

        refreshing = true

        DispatchQueue.global(
            qos: .utility
        ).async {

            // E17F5F: read the currently associated SSID without switching Wi-Fi.
            let nativeSSID = CWWiFiClient.shared()
                .interface()?.ssid() ?? ""

            let ssid: String
            if !nativeSSID.isEmpty {
                ssid = nativeSSID
            } else {
                let (networkCode, networkText) = Self.command(
                    "/usr/sbin/networksetup",
                    ["-getairportnetwork", "en0"]
                )
                let prefix = "Current Wi-Fi Network: "
                let output = networkText.trimmingCharacters(
                    in: .whitespacesAndNewlines
                )
                if networkCode == 0 && output.hasPrefix(prefix) {
                    ssid = String(output.dropFirst(prefix.count))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    ssid = ""
                }
            }

            let (_, ipText) = Self.command(
                "/usr/sbin/ipconfig",
                ["getifaddr", "en0"]
            )

            let (_, packet) = Self.command(
                "/usr/sbin/ipconfig",
                ["getpacket", "en0"]
            )

            let ip = ipText.trimmingCharacters(
                in: .whitespacesAndNewlines
            )

            let router = Self.dhcpRouter(packet)

            DispatchQueue.main.async {

                self.refreshing = false

                self.ipAddress =
                    ip.isEmpty ? "NONE" : ip

                self.router = router

                let glassesIP =
                    ip.hasPrefix("192.168.1.")

                let glassesDHCP =
                    router == "192.168.1.254"

                self.isOnGlasses =
                    ssid == self.targetSSID ||
                    (glassesIP && glassesDHCP)

                // E17F5F: initialize the return destination once when the
                // app opens on a non-glasses Wi-Fi with a verified IPv4 lease.
                // A manually saved destination always wins. Never record
                // the glasses SSID as the home SSID.
                let savedHome = (UserDefaults.standard.string(
                    forKey: "bw1300.return.homeSSID"
                ) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let currentHome = self.homeSSID.trimmingCharacters(
                    in: .whitespacesAndNewlines
                )
                if currentHome.isEmpty {
                    if !savedHome.isEmpty && savedHome != self.targetSSID {
                        self.homeSSID = savedHome
                        self.returnStatus = "HOME_SSID_RESTORED"
                    } else if !self.isOnGlasses && !self.isSwitching &&
                              !ssid.isEmpty && ssid != self.targetSSID &&
                              !ip.isEmpty && router != "NONE" {
                        self.homeSSID = ssid
                        UserDefaults.standard.set(
                            ssid, forKey: "bw1300.return.homeSSID"
                        )
                        self.returnStatus = "HOME_SSID_AUTO_SAVED"
                    }
                }

                if ssid == self.targetSSID {

                    self.networkStatus =
                        "眼鏡 Wi-Fi 已連線"

                } else if self.isOnGlasses {

                    self.networkStatus =
                        "眼鏡網段已連線（SSID 未確認）"

                } else if !ssid.isEmpty {

                    self.networkStatus = ssid

                } else if !ip.isEmpty {

                    self.networkStatus =
                        "已取得網路 IP（SSID 不可讀取）"

                } else {

                    self.networkStatus =
                        "未確認連線"
                }

                guard self.isSwitching else {
                    return
                }

                let home =
                    self.homeSSID.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    )

                if !home.isEmpty &&
                   ssid == home &&
                   !ip.isEmpty &&
                   router != "NONE" {

                    self.isSwitching = false
                    self.switchStarted = nil

                    self.returnStatus =
                        "PASS_HOME_WIFI_RETURN"

                } else if let start = self.switchStarted,
                          Date().timeIntervalSince(start) > 35 {

                    self.isSwitching = false
                    self.switchStarted = nil

                    self.returnStatus =
                        "HOLD_HOME_WIFI_NOT_CONFIRMED"
                }
            }
        }
    }

    // --------------------------------------------------
    // SAVE HOME WIFI SSID
    // --------------------------------------------------

    func saveHome() {

        let name = homeSSID.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        guard !name.isEmpty,
              name != targetSSID else {

            returnStatus =
                "HOLD_INVALID_HOME_SSID"

            return
        }

        homeSSID = name

        UserDefaults.standard.set(
            name,
            forKey: "bw1300.return.homeSSID"
        )

        returnStatus = "HOME_SSID_SAVED"
    }

    // --------------------------------------------------
    // CAPTURE CURRENT WIFI
    // --------------------------------------------------

    func captureHome() {

        refresh()

        let ssid = CWWiFiClient.shared()
            .interface()?.ssid() ?? ""

        guard !ssid.isEmpty,
              ssid != targetSSID,
              !isOnGlasses else {

            returnStatus =
                "HOLD_NOT_ON_HOME_WIFI"

            return
        }

        homeSSID = ssid
        saveHome()
    }

    // --------------------------------------------------
    // DISCONNECT GLASSES AND RETURN HOME
    // --------------------------------------------------

    func returnHome() {

        guard !isSwitching else {
            return
        }

        let home = homeSSID.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        guard !home.isEmpty,
              home != targetSSID else {

            returnStatus =
                "HOLD_SET_HOME_SSID_FIRST"

            return
        }

        guard isOnGlasses else {

            returnStatus =
                "HOLD_NOT_ON_GLASSES"

            return
        }

        saveHome()

        isSwitching = true
        switchStarted = Date()

        returnStatus =
            "正在返回家中 Wi-Fi"

        DispatchQueue.global(
            qos: .userInitiated
        ).async {

            // First check whether the desired network
            // is in the system preferred network list.
            // Do not disconnect when the profile is missing.

            let (profileCode, profileText) = Self.command(
                "/usr/sbin/networksetup",
                [
                    "-listpreferredwirelessnetworks",
                    "en0"
                ]
            )

            let preferredNames = profileText
                .components(separatedBy: .newlines)
                .dropFirst()
                .map {
                    $0.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    )
                }

            guard profileCode == 0,
                  preferredNames.contains(home) else {

                DispatchQueue.main.async {
                    self.isSwitching = false
                    self.switchStarted = nil

                    self.returnStatus =
                        "HOLD_HOME_WIFI_NOT_SAVED_IN_MAC"
                }

                return
            }

            // Explicit user action only.
            // No Wi-Fi power-off.
            // No password guessing.
            // No network profile deletion.

            CWWiFiClient.shared()
                .interface()?.disassociate()

            let (code, message) = Self.command(
                "/usr/sbin/networksetup",
                [
                    "-setairportnetwork",
                    "en0",
                    home
                ]
            )

            DispatchQueue.main.async {

                if code == 0 {

                    self.returnStatus =
                        "RETURN_REQUEST_SENT_WAITING_FOR_VERIFICATION"

                } else {

                    self.isSwitching = false
                    self.switchStarted = nil

                    self.returnStatus =
                        "HOLD_RETURN_COMMAND_ERROR=" +
                        String(code) + " " +
                        String(message.prefix(180))
                }

                self.refresh()
            }
        }
    }
}


struct BW1300PhotoItem: Identifiable {
    let id: Int
    let name: String
    let captureTime: String
    let sizeBytes: Int64
}

final class BW1300PhotoListModel: ObservableObject {

    @Published var items: [BW1300PhotoItem] = []
    @Published var status = "尚未讀取"
    @Published var summary = "請先連接眼鏡 Wi-Fi"
    @Published var busy = false

    private static func command(
        _ path: String,
        _ args: [String]
    ) -> (Int32, Data) {

        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()
            let data = pipe.fileHandleForReading
                .readDataToEndOfFile()
            process.waitUntilExit()

            return (process.terminationStatus, data)
        } catch {
            return (-1, Data())
        }
    }

    private static func text(
        _ path: String,
        _ args: [String]
    ) -> String {

        let (_, data) = command(path, args)
        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func routeField(
        _ key: String,
        _ route: String
    ) -> String {

        let prefix = key + ":"

        for line in route.components(separatedBy: .newlines) {
            let value = line.trimmingCharacters(
                in: .whitespacesAndNewlines
            )

            if value.hasPrefix(prefix) {
                return String(value.dropFirst(prefix.count))
                    .trimmingCharacters(
                        in: .whitespacesAndNewlines
                    )
            }
        }

        return "NONE"
    }

    // --------------------------------------------------
    // NETWORK SAFETY GATE
    // --------------------------------------------------

    private static func networkReady() -> Bool {

        let ip = text(
            "/usr/sbin/ipconfig",
            ["getifaddr", "en0"]
        ).trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        let dhcp = text(
            "/usr/sbin/ipconfig",
            ["getpacket", "en0"]
        )

        let route = text(
            "/sbin/route",
            ["-n", "get", "192.168.1.254"]
        )

        let leaseLine = dhcp.components(
            separatedBy: .newlines
        ).first {
            $0.trimmingCharacters(
                in: .whitespaces
            ).hasPrefix("yiaddr =")
        }

        let lease = leaseLine?
            .components(separatedBy: "=")
            .last?
            .trimmingCharacters(
                in: .whitespacesAndNewlines
            ) ?? "NONE"

        let routerLine = dhcp.components(
            separatedBy: .newlines
        ).first {
            $0.contains("router (ip_mult)")
        } ?? ""

        var router = "NONE"

        if let left = routerLine.firstIndex(of: "{"),
           let right = routerLine.firstIndex(of: "}"),
           left < right {

            router = String(
                routerLine[
                    routerLine.index(after: left)..<right
                ]
            )
        }

        let ssid = CWWiFiClient.shared()
            .interface()?.ssid() ?? ""

        let ssidOK =
            ssid.isEmpty || ssid == "DH-wI-b294"

        let iface = routeField("interface", route)
        let gateway = routeField("gateway", route)
        let flags = routeField("flags", route)

        return ssidOK &&
            ip.hasPrefix("192.168.1.") &&
            ip != "192.168.1.254" &&
            lease == ip &&
            router == "192.168.1.254" &&
            iface == "en0" &&
            gateway == "NONE" &&
            !flags.contains("GATEWAY")
    }

    // --------------------------------------------------
    // ONE READ-ONLY HTTP REQUEST
    // --------------------------------------------------

    private static func fetch()
        -> (String, String, [BW1300PhotoItem]) {

        guard networkReady() else {
            return (
                "HOLD_NETWORK_GATE",
                "尚未確認連接眼鏡網路",
                []
            )
        }

        let (code, data) = command(
            "/usr/bin/curl",
            [
                "--silent",
                "--show-error",
                "--fail",
                "--noproxy", "*",
                "--proto", "=http",
                "--connect-timeout", "3",
                "--max-time", "8",
                "--max-filesize", "1048576",
                "http://192.168.1.254/?custom=1&cmd=3015"
            ]
        )

        guard code == 0 else {
            return (
                "HOLD_HTTP_QUERY",
                "查詢失敗，curl exit=" + String(code),
                []
            )
        }

        guard data.count <= 1048576 else {
            return (
                "HOLD_RESPONSE_TOO_LARGE",
                "XML 回應過大",
                []
            )
        }

        // Native macOS Foundation XMLDocument.
        do {
            let document = try XMLDocument(
                data: data,
                options: []
            )

            guard let root = document.rootElement(),
                  root.name?.uppercased() == "LIST" else {
                return (
                    "HOLD_XML_FORMAT",
                    "XML 根元素不是 LIST",
                    []
                )
            }

            var fileNodes: [XMLElement] = []

            func walk(_ node: XMLNode) {
                if let element = node as? XMLElement,
                   element.name?.uppercased() == "FILE" {
                    fileNodes.append(element)
                }

                for child in node.children ?? [] {
                    walk(child)
                }
            }

            walk(root)

            var photos: [BW1300PhotoItem] = []

            for file in fileNodes {

                var fields: [String: String] = [:]

                for child in file.children ?? [] {
                    if let name = child.name {
                        fields[name.uppercased()] =
                            (child.stringValue ?? "")
                            .trimmingCharacters(
                                in: .whitespacesAndNewlines
                            )
                    }
                }

                guard let name = fields["NAME"],
                      !name.isEmpty,
                      let size = Int64(fields["SIZE"] ?? ""),
                      size >= 0 else {
                    continue
                }

                let upper = name.uppercased()

                guard [
                    ".JPG", ".JPEG", ".PNG", ".HEIC", ".MP4"
                ].contains(where: {
                    upper.hasSuffix($0)
                }) else {
                    continue
                }

                photos.append(
                    BW1300PhotoItem(
                        id: photos.count,
                        name: name,
                        captureTime: fields["TIME"] ?? "時間未提供",
                        sizeBytes: size
                    )
                )
            }

            let summary =
                "清單媒體節點：" +
                String(fileNodes.count) +
                "；可選媒體：" +
                String(photos.count) +
                " 個"

            return (
                "PASS_MEDIA_LIST",
                summary,
                photos
            )

        } catch {
            return (
                "HOLD_XML_PARSE",
                "XML 解析失敗",
                []
            )
        }
    }

    // --------------------------------------------------
    // USER-INITIATED LOADING
    // --------------------------------------------------

    func load() {
        guard !busy else { return }

        busy = true
        items = []
        status = "正在讀取眼鏡照片清單"
        summary = "單次唯讀查詢"

        DispatchQueue.global(
            qos: .userInitiated
        ).async {

            let result = Self.fetch()

            DispatchQueue.main.async {
                self.status = result.0
                self.summary = result.1
                self.items = result.2
                self.busy = false
            }
        }
    }
}



struct BW1300PhotoManagerPanel: View {

    @ObservedObject var photoList: BW1300PhotoListModel
    let onGlasses: Bool

    @StateObject private var transfer = BW1300TransferEngine()
    @StateObject private var aiAnalysis = BW1300AIAnalysisModel()
    @StateObject private var ocrAnalysis = BW1300OCRAnalysisModel()
    @StateObject private var photoQA = BW1300PhotoQAModel()
    @State private var selected: Set<Int> = []
    @State private var previewID: Int?
    @State private var pendingOnDemand: BW1300PendingDownload?
    @State private var onDemandStatus = ""

    // Deliberately reuses the already-verified single-file media downloader.
    // This first version keeps the fetched file in the existing download folder.
    private func requestOnDemand(_ item: BW1300PhotoItem, mode: BW1300OnDemandMode) {
        guard !transfer.downloading && pendingOnDemand == nil else {
            onDemandStatus = "HOLD_DOWNLOAD_BUSY"
            return
        }
        guard !aiAnalysis.busy && !ocrAnalysis.busy && !photoQA.busy else {
            onDemandStatus = "HOLD_ANALYSIS_BUSY"
            return
        }
        let lower = item.name.lowercased()
        guard lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") else {
            onDemandStatus = "HOLD_NOT_JPG"
            return
        }
        guard onGlasses else {
            onDemandStatus = "HOLD_CONNECT_GLASSES_WIFI_FIRST"
            return
        }
        pendingOnDemand = BW1300PendingDownload(id: item.id, name: item.name, mode: mode)
        onDemandStatus = "正在寫入 AI 快取：" + item.name
        transfer.download([item], analysisCache: true)
    }

    private func finishOnDemandIfReady(_ files: [Int: URL]) {
        guard let pending = pendingOnDemand,
              let url = files[pending.id], url.isFileURL,
              FileManager.default.fileExists(atPath: url.path) else { return }
        guard let live = photos.first(where: {
            $0.id == pending.id && $0.name == pending.name
        }) else {
            pendingOnDemand = nil
            onDemandStatus = "HOLD_MEDIA_LIST_CHANGED"
            return
        }
        // The existing downloader creates BW1300_<date>_<id>_<name>.JPG.
        // Verify the local file belongs to the chosen record, not just the reused ID.
        let fileName = url.lastPathComponent.uppercased()
        let selectedName = live.name.uppercased()
        guard fileName == selectedName || fileName.hasSuffix("_" + selectedName) else {
            pendingOnDemand = nil
            onDemandStatus = "HOLD_FILENAME_MISMATCH"
            return
        }
        pendingOnDemand = nil
        if pending.mode == .ai {
            expandedResult = "ai"
            onDemandStatus = "PASS_AI_CACHE_FETCHED"
            aiAnalysis.analyze(url: url, name: pending.name)
        } else {
            expandedResult = "ocr"
            onDemandStatus = "PASS_OCR_CACHE_FETCHED"
            ocrAnalysis.recognize(url: url, name: pending.name)
        }
    }

    @State private var expandedResult: String? = nil

    private var photos: [BW1300PhotoItem] {
        photoList.items.filter {
            let name = $0.name.lowercased()
            return name.hasSuffix(".jpg")
                || name.hasSuffix(".jpeg")
                || name.hasSuffix(".mp4")
        }
    }

    private var chosen: [BW1300PhotoItem] {
        photos.filter { selected.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {

            Text("眼鏡媒體清單")
                .font(.headline)
                .onReceive(transfer.$saved) { files in
                    finishOnDemandIfReady(files)
                }
                .onReceive(transfer.$downloading) { downloading in
                    if !downloading, let pending = pendingOnDemand,
                       transfer.saved[pending.id] == nil {
                        pendingOnDemand = nil
                        onDemandStatus = "HOLD_AUTO_FETCH: " + transfer.status
                    }
                }

            if !onDemandStatus.isEmpty {
                Text(onDemandStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            HStack {
                Button("讀取眼鏡媒體清單") {
                    selected.removeAll()
                    previewID = nil
                    expandedResult = nil
                    transfer.reset()
                    photoList.load()
                }
                .disabled(
                    !onGlasses ||
                    photoList.busy ||
                    transfer.downloading
                )

                Spacer()

                Text("\(photos.count) 個媒體")
                    .foregroundStyle(.secondary)
            }

            if photoList.busy {
                ProgressView("讀取媒體清單中")
            }

            Text(photoList.status)
                .font(.caption)
                .textSelection(.enabled)

            Text(photoList.summary)
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(photos) { item in
                HStack(spacing: 12) {

                    Toggle(
                        isOn: Binding(
                            get: {
                                selected.contains(item.id)
                            },
                            set: { enabled in
                                if enabled {
                                    selected.insert(item.id)
                                } else {
                                    selected.remove(item.id)
                                }
                            }
                        )
                    ) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.name)
                                .fontWeight(.medium)

                            Text(item.captureTime)
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            Text(
                                ByteCountFormatter.string(
                                    fromByteCount: item.sizeBytes,
                                    countStyle: .file
                                )
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(transfer.downloading)

                    // Offer AI/OCR immediately when the JPG is still on the glasses.
                    // The existing download gate and single-file integrity checks remain active.
                    if transfer.saved[item.id] == nil &&
                       (item.name.lowercased().hasSuffix(".jpg") ||
                        item.name.lowercased().hasSuffix(".jpeg")) {
                        Button("AI 分析") {
                            requestOnDemand(item, mode: .ai)
                        }
                        .disabled(!onGlasses || transfer.downloading ||
                                  pendingOnDemand != nil || aiAnalysis.busy ||
                                  ocrAnalysis.busy || photoQA.busy)
                        Button("辨識文字") {
                            requestOnDemand(item, mode: .ocr)
                        }
                        .disabled(!onGlasses || transfer.downloading ||
                                  pendingOnDemand != nil || aiAnalysis.busy ||
                                  ocrAnalysis.busy || photoQA.busy)
                    }
                    if let url = transfer.saved[item.id] {
                        if item.name.lowercased().hasSuffix(".jpg") ||
                           item.name.lowercased().hasSuffix(".jpeg") {
                            Button("AI 分析") {
                                aiAnalysis.analyze(url: url, name: item.name)
                                expandedResult = "ai"
                            }
                            .disabled(aiAnalysis.busy || transfer.downloading)
                            Button("辨識文字") {
                                ocrAnalysis.recognize(url: url, name: item.name)
                                expandedResult = "ocr"
                            }
                            .disabled(ocrAnalysis.busy || transfer.downloading)
                            Button("針對照片提問") {
                                photoQA.select(id: item.id, url: url, name: item.name)
                                expandedResult = "qa"
                            }
                            .disabled(photoQA.busy || transfer.downloading)
                        }
                        Button(
                            item.name.lowercased().hasSuffix(".mp4")
                                ? "播放" : "預覽"
                        ) {
                            if item.name.lowercased().hasSuffix(".mp4") {
                                NSWorkspace.shared.open(url)
                            } else {
                                previewID = item.id
                                expandedResult = "preview"
                            }
                        }
                    }
                }
                Divider()
            }

            HStack {
                Button("全選") {
                    selected = Set(photos.map { $0.id })
                }
                .disabled(
                    photos.isEmpty ||
                    transfer.downloading
                )

                Button("取消選取") {
                    selected.removeAll()
                }
                .disabled(
                    selected.isEmpty ||
                    transfer.downloading
                )

                Spacer()

                Button("下載選取媒體（\(chosen.count)）") {
                    transfer.download(chosen)
                }
                .disabled(
                    !onGlasses ||
                    chosen.isEmpty ||
                    chosen.count > 10 ||
                    transfer.downloading
                )
            }

            if chosen.count > 10 {
                Text("單次最多下載 10 個媒體檔案")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if transfer.downloading {
                ProgressView(transfer.progress)
            }

            Text(transfer.status)
                .font(.caption)
                .textSelection(.enabled)

            if aiAnalysis.status != "尚未分析" {
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        expandedResult = (expandedResult == "ai" ? nil : "ai")
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: expandedResult == "ai" ? "chevron.down" : "chevron.right")
                                .foregroundStyle(.secondary)
                            Text("AI 影像分析結果")
                                .font(.headline)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if expandedResult == "ai" {
                VStack(alignment: .leading, spacing: 9) {
                    Text("AI 影像分析")
                        .font(.headline)
                    Text(aiAnalysis.status)
                        .font(.caption)
                        .textSelection(.enabled)
                    if aiAnalysis.busy {
                        ProgressView("本機 Apple AI 正在分析")
                    }
                    if let result = aiAnalysis.result {
                        Text("照片：" + aiAnalysis.photoName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("場景摘要")
                            .font(.subheadline.bold())
                        Text(result.sceneSummary)
                            .textSelection(.enabled)
                        Text("畫面觀察")
                            .font(.subheadline.bold())
                        ForEach(result.observations.indices, id: \.self) { idx in
                            Text("• " + result.observations[idx])
                                .textSelection(.enabled)
                        }
                        Text("無法確定的資訊")
                            .font(.subheadline.bold())
                        if result.uncertainties.isEmpty {
                            Text("未列出不確定資訊")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(result.uncertainties.indices, id: \.self) { idx in
                                Text("• " + result.uncertainties[idx])
                                    .textSelection(.enabled)
                            }
                        }
                        Text("AI 產生內容，尚待人工核對；OCR 尚未啟用")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    .quaternary.opacity(0.2),
                    in: RoundedRectangle(cornerRadius: 10)
                )


                    }
                }
            }

            if ocrAnalysis.status != "尚未辨識" {
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        expandedResult = (expandedResult == "ocr" ? nil : "ocr")
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: expandedResult == "ocr" ? "chevron.down" : "chevron.right")
                                .foregroundStyle(.secondary)
                            Text("照片文字辨識 OCR")
                                .font(.headline)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if expandedResult == "ocr" {
                VStack(alignment: .leading, spacing: 9) {
                    Text("照片文字辨識 OCR")
                        .font(.headline)
                    Text("照片：" + ocrAnalysis.photoName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(ocrAnalysis.status)
                        .font(.caption)
                        .textSelection(.enabled)
                    if ocrAnalysis.busy {
                        ProgressView("Apple Vision 辨識中（最多約 35 秒）")
                    }
                    if !ocrAnalysis.busy && ocrAnalysis.status == "PASS_OCR_EXECUTED" {
                        if ocrAnalysis.rows.isEmpty {
                            Text("沒有辨識到文字")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(ocrAnalysis.rows) { row in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.text)
                                        .textSelection(.enabled)
                                    if let confidence = row.confidence {
                                        Text(String(format: "辨識信心值：%.2f", confidence)
                                             + (confidence < 0.65 ? "｜低信心，請核對原圖" : "｜仍建議核對"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text("未提供信心值，請核對原圖")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    Text("OCR 僅供參考，不會自動加入 AI 回答或語音朗讀")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    .quaternary.opacity(0.2),
                    in: RoundedRectangle(cornerRadius: 10)
                )


                    }
                }
            }

            if photoQA.selectedID != nil {
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        expandedResult = (expandedResult == "qa" ? nil : "qa")
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: expandedResult == "qa" ? "chevron.down" : "chevron.right")
                                .foregroundStyle(.secondary)
                            Text("AI 照片問答")
                                .font(.headline)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if expandedResult == "qa" {
                VStack(alignment: .leading, spacing: 10) {
                    Text("AI 照片問答")
                        .font(.headline)
                    Text("照片：" + photoQA.photoName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("本機 AI 依照片回答；不自動採用低信心 OCR 文字")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(photoQA.exchanges) { exchange in
                        VStack(alignment: .leading, spacing: 5) {
                            Text("問：" + exchange.question)
                                .font(.subheadline.bold())
                                .textSelection(.enabled)
                            Text("答：" + exchange.answer)
                                .textSelection(.enabled)
                            if !exchange.uncertainties.isEmpty {
                                Text("仍無法確認：" + exchange.uncertainties.joined(separator: "；"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.vertical, 5)
                    }
                    TextField("針對這張照片提問（例如：畫面中有哪些設備？）", text: $photoQA.question)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { photoQA.ask() }
                        .disabled(photoQA.busy)
                    HStack {
                        Button("送出問題") { photoQA.ask() }
                            .disabled(photoQA.busy || photoQA.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("清除問答") { photoQA.clear() }
                            .disabled(photoQA.busy)
                    }
                    if photoQA.busy { ProgressView("AI 正在回答（最多 90 秒）") }
                    Text(photoQA.status)
                        .font(.caption)
                        .textSelection(.enabled)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: 10))


                    }
                }
            }

            if let id = previewID,
               let url = transfer.saved[id],
               let image = NSImage(contentsOf: url) {
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        expandedResult = (expandedResult == "preview" ? nil : "preview")
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: expandedResult == "preview" ? "chevron.down" : "chevron.right")
                                .foregroundStyle(.secondary)
                            Text("已下載照片預覽")
                                .font(.headline)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if expandedResult == "preview" {

                VStack(alignment: .leading, spacing: 8) {
                    Text("已下載照片預覽")
                        .font(.headline)

                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 340)

                    Button("開啟照片") {
                        NSWorkspace.shared.open(url)
                    }
                }


                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            .quaternary.opacity(0.3),
            in: RoundedRectangle(cornerRadius: 12)
        )
    }
}

final class BW1300TransferEngine: ObservableObject {

    @Published var downloading = false
    @Published var progress = ""
    @Published var status = "尚未下載"
    @Published var saved: [Int: URL] = [:]

    func reset() {
        guard !downloading else { return }
        saved = [:]
        progress = ""
        status = "尚未下載"
    }

    private static func downloadOne(
        _ item: BW1300PhotoItem
    , analysisCache: Bool) -> (URL?, String) {

        guard let script = Bundle.main.path(
            forResource: analysisCache
                ? "bw1300_analysis_cache_reuse"
                : (item.name.lowercased().hasSuffix(".mp4")
                    ? "bw1300_video_safe" : "bw1300_download_safe"),
            ofType: "py"
        ) else {
            return (nil, "HOLD_HELPER_NOT_FOUND")
        }

        let process = Process()
        process.executableURL = URL(
            fileURLWithPath: "/Library/Frameworks/Python.framework/Versions/3.14/bin/python3"
        )
        process.arguments = [
            script,
            item.name,
            String(item.sizeBytes)
        ]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do {
            try process.run()

            let data = pipe.fileHandleForReading
                .readDataToEndOfFile()

            process.waitUntilExit()

            let output = String(
                data: data, encoding: .utf8
            ) ?? ""

            let lines = output.components(
                separatedBy: .newlines
            )

            let result = lines.first {
                $0.hasPrefix("RESULT=")
            } ?? "RESULT=HOLD_UNKNOWN"

            guard process.terminationStatus == 0,
                  result == (
                    item.name.lowercased().hasSuffix(".mp4")
                    ? "RESULT=PASS_SINGLE_MP4_DOWNLOAD"
                    : "RESULT=PASS_SINGLE_JPG_DOWNLOAD"
                  )
            else {
                return (nil, result)
            }

            guard let line = lines.first(where: {
                $0.hasPrefix("SAVED_FILE=")
            }) else {
                return (nil, "RESULT=HOLD_SAVED_PATH")
            }

            let path = String(
                line.dropFirst("SAVED_FILE=".count)
            )

            let url = URL(fileURLWithPath: path)

            guard FileManager.default.fileExists(
                atPath: url.path
            ) else {
                return (nil, "RESULT=HOLD_FILE_MISSING")
            }

            return (url, result)

        } catch {
            return (nil, "RESULT=HOLD_PROCESS_ERROR")
        }
    }

    func download(_ items: [BW1300PhotoItem], analysisCache: Bool = false) {

        guard !downloading,
              !items.isEmpty,
              items.count <= 10 else {
            status = "HOLD_SELECTION"
            return
        }

        downloading = true
        status = "正在下載選取照片"

        DispatchQueue.global(
            qos: .userInitiated
        ).async {

            var successes = 0
            var failure = ""

            for (index, item) in items.enumerated() {

                DispatchQueue.main.async {
                    self.progress =
                        "\(index + 1) / \(items.count)"
                }

                let result = Self.downloadOne(item, analysisCache: analysisCache)

                if let url = result.0 {
                    successes += 1

                    DispatchQueue.main.async {
                        self.saved[item.id] = url
                    }
                } else {
                    failure = result.1
                    break
                }
            }

            let containsVideo = items.contains {
                $0.name.lowercased().hasSuffix(".mp4")
            }
            let finalStatus = failure.isEmpty
                ? (containsVideo
                    ? "PASS_SELECTED_MEDIA_DOWNLOADED"
                    : "PASS_SELECTED_PHOTOS_DOWNLOADED")
                : "HOLD_PARTIAL_DOWNLOAD: " + failure

            DispatchQueue.main.async {
                self.status = finalStatus
                    + " (\(successes)/\(items.count))"
                self.downloading = false
            }
        }
    }
}



private struct BW1300AIVisualResult: Decodable {
    let sceneSummary: String
    let observations: [String]
    let uncertainties: [String]

    enum CodingKeys: String, CodingKey {
        case sceneSummary = "scene_summary"
        case observations
        case uncertainties
    }
}

private final class BW1300AIAnalysisModel: ObservableObject {
    @Published var busy = false
    @Published var status = "尚未分析"
    @Published var photoName = ""
    @Published var result: BW1300AIVisualResult?

    private static func execute(_ url: URL) -> (BW1300AIVisualResult?, String) {
        guard let appExecutable = Bundle.main.executableURL else {
            return (nil, "HOLD_APP_EXECUTABLE")
        }
        let helper = appExecutable.deletingLastPathComponent()
            .appendingPathComponent("BW1300AIProbeGuided")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            return (nil, "HOLD_AI_HELPER_MISSING")
        }
        guard url.isFileURL,
              FileManager.default.fileExists(atPath: url.path) else {
            return (nil, "HOLD_LOCAL_PHOTO_MISSING")
        }
        let ext = url.pathExtension.lowercased()
        guard ext == "jpg" || ext == "jpeg" else {
            return (nil, "HOLD_NOT_A_JPG")
        }
        let task = Process()
        task.executableURL = helper
        task.arguments = [url.path]
        let output = Pipe()
        task.standardOutput = output
        task.standardError = output
        do {
            try task.run()
            // Enforce a 120-second limit without blocking the SwiftUI thread.
            let timeoutTask = DispatchWorkItem {
                if task.isRunning { task.terminate() }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(
                deadline: .now() + 120, execute: timeoutTask
            )
            // Small bounded analysis response. Read before waiting so the pipe does not fill.
            let data = output.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            timeoutTask.cancel()
            guard task.terminationStatus == 0,
                  let message = String(data: data, encoding: .utf8),
                  message.components(separatedBy: .newlines).contains("AI_RESULT=PASS") else {
                return (nil, "HOLD_AI_RUNTIME")
            }
            guard let a = message.range(of: "AI_JSON_BEGIN\n"),
                  let b = message.range(of: "\nAI_JSON_END", range: a.upperBound..<message.endIndex) else {
                return (nil, "HOLD_AI_MARKERS")
            }
            let dataPart = Data(message[a.upperBound..<b.lowerBound].utf8)
            let decoded = try JSONDecoder().decode(BW1300AIVisualResult.self, from: dataPart)
            guard !decoded.sceneSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return (nil, "HOLD_AI_EMPTY_SUMMARY")
            }
            guard !decoded.observations.isEmpty else {
                return (nil, "HOLD_AI_NO_OBSERVATIONS")
            }
            guard decoded.observations.count <= 20 else {
                return (nil, "HOLD_AI_TOO_MANY_OBSERVATIONS")
            }
            guard decoded.uncertainties.count <= 20 else {
                return (nil, "HOLD_AI_TOO_MANY_UNCERTAINTIES")
            }
            return (decoded, "PASS_NATIVE_GUIDED_AI")
        } catch {
            return (nil, "HOLD_AI_PROCESS_OR_JSON")
        }
    }

    func analyze(url: URL, name: String) {
        guard !busy else { return }
        busy = true
        result = nil
        photoName = name
        status = "分析中：" + name
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = Self.execute(url)
            DispatchQueue.main.async {
                self.result = outcome.0
                self.status = outcome.1
                self.busy = false
            }
        }
    }
}


private struct BW1300OCRRow: Identifiable {
    let id: Int
    let text: String
    let confidence: Double?
}

private final class BW1300OCRAnalysisModel: ObservableObject {
    @Published var busy = false
    @Published var status = "尚未辨識"
    @Published var photoName = ""
    @Published var rows: [BW1300OCRRow] = []

    private static func execute(_ url: URL) -> ([BW1300OCRRow], String) {
        guard let executable = Bundle.main.executableURL else {
            return ([], "HOLD_APP_EXECUTABLE")
        }
        let helper = executable.deletingLastPathComponent()
            .appendingPathComponent("BW1300OCRAccurateProbe")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            return ([], "HOLD_OCR_HELPER_MISSING")
        }
        guard url.isFileURL,
              FileManager.default.fileExists(atPath: url.path) else {
            return ([], "HOLD_LOCAL_PHOTO_MISSING")
        }
        let ext = url.pathExtension.lowercased()
        guard ext == "jpg" || ext == "jpeg" else {
            return ([], "HOLD_NOT_A_JPG")
        }
        let task = Process()
        task.executableURL = helper
        task.arguments = [url.path]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        do {
            try task.run()
            let watchdog = DispatchWorkItem {
                if task.isRunning { task.terminate() }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(
                deadline: .now() + 35, execute: watchdog
            )
            // The isolated OCR helper caps output at 30 text observations.
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            watchdog.cancel()
            guard task.terminationStatus == 0,
                  let text = String(data: output, encoding: .utf8),
                  text.components(separatedBy: .newlines).contains("OCR_RESULT=PASS_EXECUTED") else {
                return ([], "HOLD_OCR_RUNTIME_OR_TIMEOUT")
            }
            var recognized: [Int: String] = [:]
            var confidences: [Int: Double] = [:]
            for line in text.components(separatedBy: .newlines) {
                guard let equal = line.firstIndex(of: "=") else { continue }
                let key = String(line[..<equal])
                let value = String(line[line.index(after: equal)...])
                if key.hasPrefix("OCR_"),
                   let n = Int(key.dropFirst(4)), (1...30).contains(n) {
                    recognized[n] = value
                }
                if key.hasPrefix("CONFIDENCE_"),
                   let n = Int(key.dropFirst(11)), (1...30).contains(n),
                   let d = Double(value), d.isFinite, (0...1).contains(d) {
                    confidences[n] = d
                }
            }
            let rows = recognized.keys.sorted().compactMap { n -> BW1300OCRRow? in
                guard let value = recognized[n], !value.isEmpty else { return nil }
                return BW1300OCRRow(id: n, text: value, confidence: confidences[n])
            }
            return (rows, "PASS_OCR_EXECUTED")
        } catch {
            return ([], "HOLD_OCR_PROCESS")
        }
    }

    func recognize(url: URL, name: String) {
        guard !busy else { return }
        busy = true
        rows = []
        photoName = name
        status = "文字辨識中：" + name
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = Self.execute(url)
            DispatchQueue.main.async {
                self.rows = outcome.0
                self.status = outcome.1
                self.busy = false
            }
        }
    }
}


private struct BW1300QAExchange: Identifiable {
    let id = UUID()
    let question: String
    let answer: String
    let uncertainties: [String]
}

private struct BW1300QAHistory: Codable {
    let question: String
    let answer: String
}

private struct BW1300QARequest: Encodable {
    let question: String
    let history: [BW1300QAHistory]
}

private struct BW1300QAResponse: Decodable {
    let answer: String
    let uncertainties: [String]
}

private final class BW1300PhotoQAModel: ObservableObject {
    @Published var selectedID: Int?
    @Published var photoName = ""
    @Published var question = ""
    @Published var status = "請輸入問題"
    @Published var busy = false
    @Published var exchanges: [BW1300QAExchange] = []
    private var photoURL: URL?

    func select(id: Int, url: URL, name: String) {
        guard !busy else { return }
        if selectedID != id || photoURL != url {
            exchanges = []
            question = ""
            status = "請輸入問題"
        }
        selectedID = id
        photoURL = url
        photoName = name
    }

    func clear() {
        guard !busy else { return }
        exchanges = []
        question = ""
        status = "已清除這張照片的問答紀錄"
    }

    private static func execute(url: URL, request: BW1300QARequest) -> (BW1300QAResponse?, String) {
        guard let exec = Bundle.main.executableURL else { return (nil, "HOLD_APP_EXECUTABLE") }
        let helper = exec.deletingLastPathComponent().appendingPathComponent("BW1300QAHelper")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { return (nil, "HOLD_QA_HELPER_MISSING") }
        guard url.isFileURL && FileManager.default.fileExists(atPath: url.path) else { return (nil, "HOLD_LOCAL_PHOTO_MISSING") }
        guard ["jpg", "jpeg"].contains(url.pathExtension.lowercased()) else { return (nil, "HOLD_NOT_JPG") }
        guard let data = try? JSONEncoder().encode(request) else { return (nil, "HOLD_REQUEST_JSON") }
        let task = Process()
        task.executableURL = helper
        task.arguments = [url.path]
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        task.standardInput = inputPipe
        task.standardOutput = outputPipe
        task.standardError = outputPipe
        do {
            try task.run()
            inputPipe.fileHandleForWriting.write(data)
            inputPipe.fileHandleForWriting.closeFile()
            let watchdog = DispatchWorkItem {
                if task.isRunning { task.terminate() }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 90, execute: watchdog)
            let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            watchdog.cancel()
            guard task.terminationStatus == 0,
                  let msg = String(data: outputData, encoding: .utf8),
                  msg.components(separatedBy: .newlines).contains("QA_RESULT=PASS")
            else { return (nil, "HOLD_QA_TIMEOUT_OR_RUNTIME") }
            guard let a = msg.range(of: "QA_JSON_BEGIN\n"),
                  let b = msg.range(of: "\nQA_JSON_END", range: a.upperBound..<msg.endIndex)
            else { return (nil, "HOLD_QA_MARKERS") }
            let json = Data(msg[a.upperBound..<b.lowerBound].utf8)
            let answer = try JSONDecoder().decode(BW1300QAResponse.self, from: json)
            guard !answer.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  answer.answer.count <= 3000,
                  answer.uncertainties.count <= 8
            else { return (nil, "HOLD_QA_SCHEMA") }
            return (answer, "PASS_IMAGE_QA")
        } catch {
            return (nil, "HOLD_QA_PROCESS")
        }
    }

    func ask() {
        guard !busy, let url = photoURL, let id = selectedID else { return }
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, q.count <= 300 else {
            status = "HOLD_QUESTION_LENGTH_1_TO_300"
            return
        }
        let history = exchanges.suffix(3).map {
            BW1300QAHistory(question: $0.question, answer: $0.answer)
        }
        let request = BW1300QARequest(question: q, history: history)
        busy = true
        status = "回答中：" + photoName
        question = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = Self.execute(url: url, request: request)
            DispatchQueue.main.async {
                guard self.selectedID == id else { self.busy = false; return }
                if let answer = outcome.0 {
                    self.exchanges.append(BW1300QAExchange(
                        question: q, answer: answer.answer,
                        uncertainties: answer.uncertainties
                    ))
                } else {
                    self.question = q
                }
                self.status = outcome.1
                self.busy = false
            }
        }
    }
}

// Scoped only to the new on-demand image fetch UI. Download/media protocol
// implementation remains copied byte-for-byte from the existing app.
private enum BW1300OnDemandMode: Equatable {
    case ai
    case ocr
}
private struct BW1300PendingDownload {
    let id: Int
    let name: String
    let mode: BW1300OnDemandMode
}


// Wi-Fi device credential is user-managed in macOS Keychain, never committed.
// Service/account must be provisioned before rebuilding and using this app.
private enum BW1300WiFiKeychainCredential {
    enum CredentialError: LocalizedError {
        case missing
        var errorDescription: String? {
            "BW1300 Wi-Fi credential missing from macOS Keychain"
        }
    }

    static func read() throws -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.bw1300.glasses.wifi",
            kSecAttrAccount as String: "BW1300",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let bytes = result as? Data,
              let value = String(data: bytes, encoding: .utf8),
              !value.isEmpty else {
            throw CredentialError.missing
        }
        return value
    }
}
