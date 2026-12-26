import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Stands in for HandoffService: one item this app accepts and one it must refuse.
final class HandoffStub: URLProtocol {
    static var items: [String: Data] = [:]
    static var seen: [String] = []
    static var refuseSignIn = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let method = request.httpMethod ?? "", path = request.url?.path ?? ""
        HandoffStub.seen.append(method + " " + path)
        var status = 404
        var body = Data()
        let signed = request.value(forHTTPHeaderField: "Authorization") == "Bearer token-1"
            && request.value(forHTTPHeaderField: "X-Handoff-Nonce") == "nonce-nonce-nonce-nonce-1"
        if path == "/v1/nonce", method == "GET" {
            precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
            status = 200
            body = Data(#"{"nonce":"nonce-nonce-nonce-nonce-1","expires":1}"#.utf8)
        } else if HandoffStub.refuseSignIn || !signed {
            status = 401
        } else if path == "/v1/drafts", method == "GET" {
            status = 200
            let list = HandoffStub.items.keys.sorted().map { ["id": $0] }
            body = try! JSONSerialization.data(withJSONObject: ["items": list])
        } else if path == "/v1/drafts", method == "DELETE" {
            HandoffStub.items = [:]
            status = 204
        } else if path.hasPrefix("/v1/drafts/"), let item = HandoffStub.items[String(path.dropFirst(11))] {
            if method == "GET" { status = 200; body = item }
            if method == "DELETE" { HandoffStub.items[String(path.dropFirst(11))] = nil; status = 204 }
        }
        let reply = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main enum VerifyWebRecord {
    /// What the app does after signing in: every acceptable item is stored here
    /// and only then removed from the server; a refused one stays there.
    static func handoff(_ sample: [String: Any]) async throws {
        let refusedOrigins: [String?] = [nil, "", "http://handoff.example", "https://handoff.example/", "https://handoff.example/v1",
            "https://user@handoff.example", "https://handoff.example:8443", "https://handoff.example?x=1", "handoff.example"]
        for bad in refusedOrigins {
            precondition(WebHandoffClient(origin: bad) == nil)
        }
        let setup = URLSessionConfiguration.ephemeral
        setup.protocolClasses = [HandoffStub.self]
        let client = WebHandoffClient(origin: "https://handoff.example", session: URLSession(configuration: setup))!
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = WebRecordLibrary(root: root)
        let good = UUID().uuidString, refused = UUID().uuidString
        var first = sample
        first["id"] = good
        var second = sample
        second["id"] = refused
        second["day"] = "2025-02-29"
        let firstData = try JSONSerialization.data(withJSONObject: first)
        let secondData = try JSONSerialization.data(withJSONObject: second)
        HandoffStub.items = [good: firstData, refused: secondData]
        let nonce = try await client.nonce()
        precondition(nonce == "nonce-nonce-nonce-nonce-1")
        let pass = WebHandoffClient.Pass(token: "token-1", nonce: nonce)
        let outcome = try await client.receive(pass, into: store)
        precondition(outcome == WebHandoffClient.Outcome(saved: 1, skipped: 1))
        precondition(Set(HandoffStub.items.keys) == [refused])
        precondition(HandoffStub.seen.filter { $0.hasPrefix("DELETE") } == ["DELETE /v1/drafts/" + good])
        let kept = try await store.list()
        precondition(kept.rows.map(\.id.uuidString) == [good])
        // The same item again (an earlier try stored it but could not remove it): removed there, still one here.
        HandoffStub.items[good] = firstData
        let again = try await client.receive(pass, into: store)
        precondition(again == WebHandoffClient.Outcome(saved: 1, skipped: 1) && HandoffStub.items[good] == nil)
        let still = try await store.list()
        precondition(still.rows.count == 1)
        // Something else under a number already used here is neither stored nor removed.
        var other = first
        other["name"] = "あめ"
        HandoffStub.items[good] = try JSONSerialization.data(withJSONObject: other)
        let third = try await client.receive(pass, into: store)
        precondition(third == WebHandoffClient.Outcome(saved: 0, skipped: 2) && HandoffStub.items[good] != nil)
        // A sign-in the server does not accept changes nothing.
        do {
            _ = try await client.receive(WebHandoffClient.Pass(token: "token-2", nonce: nonce), into: store)
            fatalError("wrong token accepted")
        } catch WebHandoffClient.Problem.signIn {}
        HandoffStub.refuseSignIn = true
        do {
            try await client.discard(pass)
            fatalError("refused sign-in accepted")
        } catch WebHandoffClient.Problem.signIn {}
        precondition(HandoffStub.items.count == 2)
        HandoffStub.refuseSignIn = false
        try await client.discard(pass)
        precondition(HandoffStub.items.isEmpty)
        let empty = try await client.receive(pass, into: store)
        precondition(empty == WebHandoffClient.Outcome())
    }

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
        try await handoff(["format":"jp.nekowidget.web-record", "version":1, "name":"むぎ", "day":"2024-02-29",
                           "kind":"vet", "fields":["symptoms":"朝から食欲がない"], "jpeg":(jpeg as Data).base64EncodedString()])
        print("Web cat records: six formats, photos, text, validation, save, duplicate, delete and hand-off passed")
    }
}
