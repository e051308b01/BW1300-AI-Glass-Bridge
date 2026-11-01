import XCTest
import Foundation
@testable import BW1300SharedCore

final class SharedCoreTests: XCTestCase {
    func testKnownDeviceInfoCommand() throws {
        let bytes = try BWBLECodec.makeCommand(0x55)
        XCTAssertEqual(Array(bytes), [0xAB, 0x55, 0x00, 0x03, 0x55, 0x00, 0x55])
        let frame = try BWBLECodec.decode(bytes)
        XCTAssertEqual(frame.command, 0x55)
        XCTAssertEqual(frame.payload, Data([0x00]))
    }

    func testObservedBatteryEventAndChecksum() throws {
        let packet = Data([0xAC, 0x55, 0x00, 0x04, 0x53, 0x01, 0x0A, 0x5E])
        let decoded = try BWBLECodec.decode(packet)
        XCTAssertTrue(decoded.isIncoming)
        XCTAssertEqual(decoded.command, 0x53)
        XCTAssertEqual(decoded.payload, Data([0x01, 0x0A]))
        var broken = [UInt8](packet)
        broken[broken.count - 1] = 0x00
        XCTAssertThrowsError(try BWBLECodec.decode(Data(broken)))
    }

    func testPhotoAndVideoXML() throws {
        let xml = #"""
        <LIST><ALLFILE>
         <FILE><NAME>IMAG0004.JPG</NAME><FPATH>A:/DCIM/100HUNTI/IMAG0004.JPG</FPATH><SIZE>1083634</SIZE><TIME>2026/11/01 15:15:58</TIME></FILE>
         <FILE><NAME>IMAG0006.MP4</NAME><FPATH>A:/DCIM/100HUNTI/IMAG0006.MP4</FPATH><SIZE>8968396</SIZE><TIME>2026/11/01 16:26:18</TIME></FILE>
        </ALLFILE></LIST>
        """#
        let items = try BWMediaListParser.parse(Data(xml.utf8))
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].kind, .photo)
        XCTAssertEqual(items[1].kind, .video)
        XCTAssertEqual(items[1].bytes, 8_968_396)
    }

    func testUnsafePathBlocked() {
        XCTAssertThrowsError(try BWMediaItem(name: "IMAG0004.JPG",
            remotePath: "A:/DCIM/../IMAG0004.JPG", bytes: 100, recordedTime: ""))
    }

    func testJPEGValidation() throws {
        let bytes = Data([0xff, 0xd8, 0x12, 0xff, 0xd9])
        let item = try BWMediaItem(name: "A.JPG", remotePath: "A:/DCIM/A.JPG",
                                    bytes: Int64(bytes.count), recordedTime: "")
        let evidence = try BWDownloadValidator.verify(bytes, for: item)
        XCTAssertTrue(evidence.signatureVerified)
        XCTAssertEqual(evidence.bytes, 5)
        XCTAssertThrowsError(try BWDownloadValidator.verify(Data([1,2,3,4,5]), for: item))
    }

    func testMP4BoxValidation() throws {
        func box(_ fourCC: String) -> [UInt8] {
            [0,0,0,8] + Array(fourCC.utf8)
        }
        let bytes = Data(box("ftyp") + box("mdat") + box("moov"))
        let item = try BWMediaItem(name: "A.MP4", remotePath: "A:/DCIM/A.MP4",
                                    bytes: Int64(bytes.count), recordedTime: "")
        let evidence = try BWDownloadValidator.verify(bytes, for: item)
        XCTAssertTrue(evidence.signatureVerified)
    }

    func testAIJSONRoundTrip() throws {
        let record = BWAIAnalysis(mediaID: "A:/DCIM/A.JPG", engine: "test",
            observedDescription: "A label on a wall", recognizedText: ["Artist"],
            unverifiedClaims: ["Possible year 1920"])
        let serialized = try JSONEncoder().encode(record)
        XCTAssertEqual(try JSONDecoder().decode(BWAIAnalysis.self, from: serialized), record)
    }
}
