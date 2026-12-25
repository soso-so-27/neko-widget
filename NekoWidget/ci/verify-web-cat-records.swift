import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

@main enum VerifyWebRecord {
    static func reject(_ data: Data) {
        do {
            _ = try WebCatRecord.decode(data)
            fatalError("invalid input was accepted")
        } catch {}
    }

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WebRecordLibrary(root: root)
        let jpeg = CFDataCreateMutable(nil, 0)!
        let output = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil)!
        let ctx = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        CGImageDestinationAddImage(output, ctx.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(output))
        for kind in WebCatRecord.Kind.allCases {
            let fields = Dictionary(uniqueKeysWithValues: kind.keys.map { ($0,"日本語 / Hello 🐈") })
            let body: [String:Any] = [
                "format":"jp.nekowidget.web-record", "version":1, "id": UUID().uuidString,
                "name":"むぎ", "day":"2024-02-29", "kind":kind.rawValue, "fields": fields,
                "jpeg":(jpeg as Data).base64EncodedString()
            ]
            let item = try WebCatRecord.decode(JSONSerialization.data(withJSONObject: body))
            precondition(item.fields == fields && item.jpeg == (jpeg as Data))
            try await store.add(item)
            do {
                try await store.add(item)
                fatalError("duplicate accepted")
            } catch WebCatRecord.Problem.duplicate {}
            let back = try await store.load(item.id)
            precondition(back == item)
            let index = try await store.list()
            precondition(index.rows.count == 1 && !index.hasUnreadable)
            try await store.remove(item)
            let empty = try await store.list()
            precondition(empty.rows.isEmpty)
            for (key, value) in [("kind","x" as Any),("day","2025-02-29"),("id","../x"),("version",2),
                                 ("fields",["secret":"value"]),("jpeg","AAAA")] {
                var bad = body
                bad[key] = value
                reject(try JSONSerialization.data(withJSONObject: bad))
            }
            var plain = body
            plain.removeValue(forKey: "jpeg")
            let textOnly = try WebCatRecord.decode(JSONSerialization.data(withJSONObject: plain))
            precondition(textOnly.jpeg == nil)
        }
        reject(Data(repeating: 0, count: WebCatRecord.limit + 1))
        print("Web cat records: six formats, photos, text, validation, save, duplicate and delete passed")
    }
}
