import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

public enum BWMediaKind: String, Codable {
    case photo, video, unsupported

    public static func from(name: String) -> Self {
        let suffix = (name as NSString).pathExtension.uppercased()
        switch suffix {
        case "JPG", "JPEG": return .photo
        case "MP4", "MOV": return .video
        default: return .unsupported
        }
    }
}

public struct BWMediaItem: Codable, Equatable, Identifiable {
    public let name: String
    public let remotePath: String
    public let bytes: Int64
    public let recordedTime: String
    public let kind: BWMediaKind

    public var id: String { remotePath }

    public init(name: String, remotePath: String, bytes: Int64,
                recordedTime: String) throws {
        let path = remotePath.replacingOccurrences(of: "\\", with: "/")
        guard path.hasPrefix("A:/"), !name.isEmpty, bytes > 0,
              path.split(separator: "/").allSatisfy({ part in
                  let s = String(part)
                  return s != "." && s != ".." &&
                      s.range(of: "^[A-Za-z0-9_.:-]+$", options: .regularExpression) != nil
              }), path.split(separator: "/").last.map(String.init) == name else {
            throw BWMediaError.unsafePathOrMetadata
        }
        self.name = name
        self.remotePath = path
        self.bytes = bytes
        self.recordedTime = recordedTime
        self.kind = BWMediaKind.from(name: name)
    }
}

public enum BWMediaError: Error, Equatable {
    case oversizedList
    case invalidXML
    case unsafePathOrMetadata
    case missingMedia
}

public enum BWMediaListParser {
    public static func parse(_ xml: Data) throws -> [BWMediaItem] {
        guard xml.count <= 1_048_576 else { throw BWMediaError.oversizedList }
        // Reject DTD and custom entity declarations; external resolution disabled as well.
        let upper = String(decoding: xml, as: UTF8.self).uppercased()
        guard !upper.contains("<!DOCTYPE"), !upper.contains("<!ENTITY") else {
            throw BWMediaError.invalidXML
        }
        let decoder = BWMediaXMLDelegate()
        let parser = XMLParser(data: xml)
        parser.shouldResolveExternalEntities = false
        parser.delegate = decoder
        guard parser.parse(), decoder.rootName == "LIST" else {
            throw BWMediaError.invalidXML
        }
        return try decoder.records.map { item in
            guard let name = item["NAME"],
                  let path = item["FPATH"],
                  let size = item["SIZE"],
                  let n = Int64(size) else {
                throw BWMediaError.unsafePathOrMetadata
            }
            return try BWMediaItem(name: name, remotePath: path,
                                   bytes: n, recordedTime: item["TIME"] ?? "")
        }
    }
}

private final class BWMediaXMLDelegate: NSObject, XMLParserDelegate {
    var rootName = ""
    var records: [[String: String]] = []
    private var inFile = false
    private var current: [String: String] = [:]
    private var activeField: String?

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        let key = elementName.uppercased()
        if rootName.isEmpty { rootName = key }
        if key == "FILE" {
            inFile = true
            current = [:]
        } else if inFile {
            activeField = key
            current[key] = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if let key = activeField, inFile { current[key, default: ""] += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        if elementName.uppercased() == "FILE" {
            records.append(current.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            current = [:]
            inFile = false
        } else if activeField == elementName.uppercased() {
            activeField = nil
        }
    }
}
