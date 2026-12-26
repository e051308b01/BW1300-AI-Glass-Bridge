import XCTest
import Foundation
@testable import BW1300SharedCore

final class BridgeClientTests: XCTestCase {
    func testBLECommandBuildersAndEventParser() throws {
        XCTAssertEqual(
            Array(BWBLECodec.batteryQueryCommand()),
            [0xAB, 0x55, 0x00, 0x03, 0x17, 0x00, 0x17]
        )
        XCTAssertEqual(
            Array(BWBLECodec.wakeWiFiCommand()),
            [0xAB, 0x55, 0x00, 0x03, 0x39, 0x30, 0x69]
        )

        // Incoming battery response: 85%, charging flag = 1 -> 0x17 + 0x08 + 0x05 + 0x01 = 0x25
        let battPacket = Data([0xAC, 0x55, 0x00, 0x05, 0x17, 0x08, 0x05, 0x01, 0x25])
        let battFrame = try BWBLECodec.decode(battPacket)
        let battEvent = BWBLECodec.parseEvent(from: battFrame)
        XCTAssertEqual(
            battEvent,
            .battery(BWBatteryReading(percent: 85, isChargingCandidate: true, rawPayload: Data([0x08, 0x05, 0x01])))
        )

        // Incoming SSID notification (0x25)
        let ssidBytes = Array("DH-wI-b294".utf8)
        let checksum = ssidBytes.reduce(UInt8(0x25)) { $0 &+ $1 }
        let len = UInt16(ssidBytes.count + 2)
        var ssidPacket: [UInt8] = [0xAC, 0x55, UInt8(len >> 8), UInt8(len & 0xFF), 0x25]
        ssidPacket.append(contentsOf: ssidBytes)
        ssidPacket.append(checksum)
        let ssidFrame = try BWBLECodec.decode(Data(ssidPacket))
        XCTAssertEqual(BWBLECodec.parseEvent(from: ssidFrame), .wifiSSID("DH-wI-b294"))

        // Hardware-observed 0x53 battery push: charging=1, percent=5%
        let pushPacket = Data([0xAC, 0x55, 0x00, 0x04, 0x53, 0x01, 0x05, 0x59])
        let pushFrame = try BWBLECodec.decode(pushPacket)
        XCTAssertEqual(
            BWBLECodec.parseEvent(from: pushFrame),
            .batteryPush(BWBatteryReading(percent: 5, isChargingCandidate: true, rawPayload: Data([0x01, 0x05])))
        )

        // Hardware-observed 0x39 Wi-Fi wake accepted (0x01) vs refused (0x00)
        let ackOK = try BWBLECodec.decode(Data([0xAC, 0x55, 0x00, 0x03, 0x39, 0x01, 0x3A]))
        XCTAssertEqual(BWBLECodec.parseEvent(from: ackOK), .wifiWakeAck(accepted: true, rawPayload: Data([0x01])))
        let ackRefused = try BWBLECodec.decode(Data([0xAC, 0x55, 0x00, 0x03, 0x39, 0x00, 0x39]))
        XCTAssertEqual(BWBLECodec.parseEvent(from: ackRefused), .wifiWakeAck(accepted: false, rawPayload: Data([0x00])))

        // Hardware-observed 0x45 Wi-Fi AP active (tail 0x01) vs inactive (all zero)
        let apActive = try BWBLECodec.decode(Data([0xAC, 0x55, 0x00, 0x0C, 0x45, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0x46]))
        if case .wifiStatus45(let active, _) = BWBLECodec.parseEvent(from: apActive) {
            XCTAssertTrue(active)
        } else {
            XCTFail("Expected wifiStatus45 active")
        }
    }

    func testNovatekMediaURLMapping() throws {
        let client = BWNovatekClient()
        let item = try BWMediaItem(
            name: "IMAG0004.JPG",
            remotePath: "A:/DCIM/100HUNTI/IMAG0004.JPG",
            bytes: 1024,
            recordedTime: "2026/11/01 15:15:58"
        )
        let url = try client.mediaURL(for: item)
        XCTAssertEqual(url.absoluteString, "http://192.168.1.254/DCIM/100HUNTI/IMAG0004.JPG")
    }

    func testGeminiEndpointAndResponseParsing() throws {
        let client = BWGeminiClient(
            configuration: BWGeminiConfiguration(apiKey: "test-key", model: "gemini-3.5-flash-lite")
        )
        let url = try client.endpointURL()
        XCTAssertEqual(
            url.absoluteString,
            "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent"
        )

        let badClient = BWGeminiClient(
            configuration: BWGeminiConfiguration(apiKey: "test-key", model: "../bad")
        )
        XCTAssertThrowsError(try badClient.endpointURL())

        let responseJSON = #"""
        {
          "candidates": [
            {
              "content": {
                "parts": [
                  {
                    "text": "{\"observed_description\":\"書桌上有筆電與咖啡杯\",\"recognized_text\":[\"BW1300\"],\"unverified_claims\":[],\"observations\":[\"銀色筆電\",\"白色馬克杯\"]}"
                  }
                ]
              }
            }
          ]
        }
        """#
        let rawText = try BWGeminiClient.extractText(from: Data(responseJSON.utf8))
        let structured = BWGeminiClient.parseStructuredAnalysis(from: rawText)
        XCTAssertEqual(structured?.observedDescription, "書桌上有筆電與咖啡杯")
        XCTAssertEqual(structured?.recognizedText, ["BW1300"])
        XCTAssertEqual(structured?.observations, ["銀色筆電", "白色馬克杯"])
    }
}
