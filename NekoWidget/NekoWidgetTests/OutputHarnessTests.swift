import XCTest
import SwiftUI
import UIKit
import PDFKit
@testable import NekoWidget

final class OutputHarnessTests: XCTestCase {
    @MainActor
    func testWindowInvitationExcludesRemovedAndAmbiguousCats() {
        var milo = CatCareRecord(catID: UUID())
        milo.name = .init(value: "Milo", editedAt: Date(), editedBy: "fixture")
        var luna = CatCareRecord(catID: UUID())
        luna.name = .init(value: " Luna ", editedAt: Date(), editedBy: "fixture")
        XCTAssertNil(GroupWindowPresentation.invitationName(in: [milo, luna]))
        milo.deletedAt = Date()
        XCTAssertNil(GroupWindowPresentation.invitationName(in: [milo]))
        XCTAssertEqual(GroupWindowPresentation.invitationName(in: [milo, luna]), "Luna")
    }

    @MainActor
    func testSmallWeightDeltaSurvivesBothDocumentUnitsAndLanguages() throws {
        let day = try XCTUnwrap(CatCareDay(year: 2026, month: 12, day: 10))
        let next = try XCTUnwrap(CatCareDay(year: 2026, month: 12, day: 11))
        var cat = CatCareRecord(catID: UUID())
        cat.weights = [.init(measuredOn: day, grams: 4200, editedAt: Date(), editedBy: "fixture"),
                       .init(measuredOn: next, grams: 4201, editedAt: Date(), editedBy: "fixture")]
        for language in ["ja", "en"] {
            for unit in ["kg", "lb"] {
                let line = NekoOutput.$language.withValue(language) {
                    NekoOutput.$weight.withValue(unit) { CatCareSummary.weightTrend(cat)?.first ?? "" }
                }
                XCTAssertTrue(line.contains(unit == "kg" ? "＋0.001" : "＋0.002"), line)
            }
        }
    }


    @MainActor
    func testPaperIdeaRespectsEditsEligibilityAndExactShelfCrop() throws {
        typealias Leaf = MonthlyBookView.Leaf
        let photos = (0..<9).map { PhotoPresentation(localIdentifier: "paper-\($0)") }
        let cover = photos[0]
        let summary = Leaf.nine(photos, "名前")
        func proposal(_ prints: [PhotoPresentation]) -> AnnualPaperIdea? {
            let body = prints.map { Leaf.photo($0, nil) }
            return AnnualPaperIdea(year: 2026, names: "名前", shelfWindow: cover,
                                   leaves: [.cover("名前")] + body + [summary])
        }
        XCTAssertNil(proposal(Array(photos.dropFirst())))
        XCTAssertNil(proposal(Array(repeating: cover, count: 9)))
        XCTAssertEqual(proposal(Array(photos.reversed()))?.window, cover)
        var edited = photos
        edited[0] = PhotoPresentation(localIdentifier: "replacement")
        XCTAssertNil(try XCTUnwrap(proposal(edited)).window)
        edited[0] = PhotoPresentation(localIdentifier: cover.localIdentifier,
                                      catBoundingBox: CGRect(x: 0, y: 0, width: 0.25, height: 0.25))
        XCTAssertNil(try XCTUnwrap(proposal(edited)).window)
    }

    func testPaperTransportHasOnlyTheChoiceAndAnIndependentRetryToken() throws {
        XCTAssertEqual(PaperInterest.allCases.map(\.rawValue), ["wouldBuy", "lowerPrice", "digital"])
        for choice in PaperInterest.allCases {
            let ballot = PaperBallot(choice: choice, nonce: UUID())
            let data = try JSONEncoder().encode(ballot)
            XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: data),
                           ["choice": choice.rawValue, "nonce": ballot.nonce.uuidString])
        }
        XCTAssertNil(UsageCounter.paperEndpoint(from: nil))
        for url in ["http://example.org/v1/usage", "https://example.org/wrong",
                    "https://example.org/v1/usage?name=abc", "https://abc@example.org/v1/usage"] {
            XCTAssertNil(UsageCounter.paperEndpoint(from: URL(string: url)))
        }
        XCTAssertEqual(UsageCounter.paperEndpoint(from: URL(string: "https://example.org/v1/usage"))?.absoluteString,
                       "https://example.org/v1/paper-a5-20p-5980")
    }

    @MainActor
    func testPaperAvailabilityFollowsRegionEvenForPendingAnswers() async throws {
        for id in ["en_JP", "ja_JP", "en_US", "ja_US", "fr_FR"] {
            XCTAssertEqual(PaperInterest.isAvailable(in: Locale(identifier: id).region?.identifier), id.hasSuffix("_JP"))
        }
        XCTAssertFalse(PaperInterest.isAvailable(in: nil))
        let suite = "test.paper." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var region = "US"
        var calls: [PaperBallot] = []
        let poll = PaperPoll(defaults: defaults, isEligible: { PaperInterest.isAvailable(in: region) }) { ballot in
            calls.append(ballot)
            return calls.count == 2
        }
        poll.select(.digital)
        XCTAssertNil(defaults.object(forKey: PaperInterest.storageKey))
        region = "JP"
        poll.select(.wouldBuy)
        region = "US"
        await poll.submit()
        XCTAssertTrue(calls.isEmpty)
        region = "JP"
        await poll.submit()
        let pending = try XCTUnwrap(defaults.data(forKey: PaperInterest.storageKey))
        region = "US"
        await poll.submit()
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(defaults.data(forKey: PaperInterest.storageKey), pending)
        region = "JP"
        await poll.submit()
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls.first, calls.last)
    }

    @MainActor
    func testPaperDraftFrom456NeedsAnExplicitSubmitAndRetriesOnlyOnTap() async throws {
        let suite = "test.paper." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("lowerPrice", forKey: "album.paper.a5.20p.5980.v1")
        var calls: [PaperBallot] = []
        let poll = PaperPoll(defaults: defaults, isEligible: { true }) { ballot in
            calls.append(ballot)
            return false
        }
        XCTAssertEqual(poll.phase, .draft(.lowerPrice))
        poll.select(nil)
        await poll.submit()
        poll.select(.wouldBuy)
        poll.select(.digital)
        XCTAssertTrue(calls.isEmpty)
        await poll.submit()
        let original = try XCTUnwrap(calls.first)
        XCTAssertEqual(original.choice, .digital)
        XCTAssertEqual(poll.phase, .unconfirmed(original))
        let reopened = PaperPoll(defaults: defaults, isEligible: { true }) { ballot in
            calls.append(ballot)
            return true
        }
        reopened.select(.wouldBuy)
        XCTAssertEqual(reopened.phase, .unconfirmed(original))
        XCTAssertEqual(calls, [original])
        await reopened.submit()
        XCTAssertEqual(reopened.phase, .received)
        await reopened.submit()
        let received = PaperPoll(defaults: defaults, isEligible: { true }) { _ in XCTFail("Received answer was sent again"); return false }
        received.select(.lowerPrice)
        await received.submit()
        XCTAssertEqual(received.phase, .received)
        XCTAssertEqual(calls, [original, original])
        XCTAssertEqual(defaults.string(forKey: PaperInterest.storageKey), "received")
    }

    @MainActor
    func testPaperDoubleTapWhileSendingDoesNotSendAgain() async throws {
        let suite = "test.paper." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var calls = 0
        weak var current: PaperPoll?
        let poll = PaperPoll(defaults: defaults, isEligible: { true }) { ballot in
            calls += 1
            guard calls == 1 else { return false }
            XCTAssertEqual(current?.phase, .sending(ballot))
            await current?.submit()
            return true
        }
        current = poll
        poll.select(.wouldBuy)
        await poll.submit()
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(poll.phase, .received)
    }

    func testTrialStagesAreScopedToFirstLaunchAndItsReportingBuild() throws {
        let build = "1.0.4 (452)"
        let day = "2026-12-13"
        var earlier = UsageLedger()
        earlier.record(.firstOpen, day: day)
        earlier.record(.trialTapped, day: day)
        let old = try JSONDecoder().decode(UsageLedger.self, from: JSONEncoder().encode(earlier))
        XCTAssertNil(old.snapshot(for: old.days[0], app: build, os: "26"))
        var new = UsageLedger()
        new.record(.firstOpen, day: day, openingApp: build)
        new.record(.trialVerified, day: day)
        new.record(.plusOfferShown(.settings), day: day)
        new.record(.trialReady, day: day)
        let record = try XCTUnwrap(new.days.first)
        XCTAssertEqual(new.snapshot(for: record, app: build, os: "26")?.counts,
                       ["first_open": 1, "offer_seen": 1, "trial_ready": 1])
        new.record(.trialTapped, day: day)
        new.record(.trialTapped, day: day)
        new.record(.trialVerified, day: day)
        XCTAssertNil(record.dailyAccepted)
        new.acknowledgeDaily(record)
        let reloaded = try JSONDecoder().decode(UsageLedger.self, from: JSONEncoder().encode(new))
        XCTAssertEqual(reloaded.days.first?.dailyAccepted, true)
        var replaced = reloaded
        replaced.remove(day: day, batch: record.batch)
        replaced.markOpened(day: day)
        replaced.acknowledgeDaily(record)
        XCTAssertNil(replaced.days.first?.dailyAccepted)
        let report = try XCTUnwrap(reloaded.snapshot(for: record, app: build, os: "26"))
        XCTAssertEqual(report.counts["trial_tapped"], 1)
        XCTAssertEqual(report.counts["trial_verified"], 1)
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: report.body()) as? [String: Any])
        XCTAssertEqual(Set(sent.keys), ["schema", "app", "day", "os", "counts", "batch"])
        for other in ["1.0.4 (451)", "1.0.4 (453)", "1.0.5 (452)"] {
            XCTAssertNil(reloaded.snapshot(for: record, app: other, os: "26"))
        }
    }

    @MainActor
    func testMonthProgressUsesBookScenesAndDoesNotPromiseAnUnconfirmedBook() throws {
        let calendar = Calendar.nekoGregorian
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 18)))
        func photo(_ index: Int, confident: Bool = true) -> PhotoPresentation {
            PhotoPresentation(localIdentifier: "\(index)", creationDate: now.addingTimeInterval(Double(index * 60)),
                              isConfidentCat: confident)
        }
        let rapidPair = [0, 1].map { index in
            PhotoPresentation(localIdentifier: "burst-\(index)",
                              creationDate: now.addingTimeInterval(Double(index)),
                              catBoundingBox: CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.4),
                              largestCatAreaRatio: 0.16, hasCurrentAlbumAnalysis: true)
        }
        XCTAssertEqual(AlbumMonthProgress(photos: rapidPair, now: now)?.sceneCount, 1)
        let empty = try XCTUnwrap(AlbumMonthProgress(photos: [], now: now))
        XCTAssertEqual(empty.shelfLabel, NekoDisplayLocale.usesEnglish ? "Getting ready" : "準備中")
        XCTAssertEqual(empty.status, NekoDisplayLocale.usesEnglish ? "Getting ready" : "準備中")
        XCTAssertFalse(empty.ready)
        XCTAssertEqual(empty.progressTitle, NekoDisplayLocale.usesEnglish ? "Even one cat photo is enough for a collection next month." : "猫の写真が1枚でも、翌月に作品がとどきます。")
        XCTAssertEqual(AlbumMonthProgress(photos: rapidPair, now: now)?.ready, true)
        let four = (0..<4).map { photo($0) }
        let partial = try XCTUnwrap(AlbumMonthProgress(photos: four + [photo(0), PhotoPresentation(localIdentifier: "unknown")], now: now))
        XCTAssertEqual(partial.sceneCount, 4)
        XCTAssertTrue(partial.ready)
        XCTAssertEqual(partial.shelfLabel, NekoDisplayLocale.usesEnglish ? "Arrives Jan 1" : "1月1日お届け")
        XCTAssertEqual(partial.status, NekoDisplayLocale.usesEnglish ? "Arrives January 1" : "1月1日にお届け")
        XCTAssertEqual(partial.progressTitle, partial.status)
        let nextYear = PhotoPresentation(localIdentifier: "new", creationDate: partial.arrives)
        let ready = try XCTUnwrap(AlbumMonthProgress(photos: four + [photo(4), nextYear], now: now))
        XCTAssertTrue(ready.ready)
        XCTAssertEqual(ready.sceneCount, 5)
        XCTAssertEqual(ready.shelfLabel, NekoDisplayLocale.usesEnglish ? "Arrives Jan 1" : "1月1日お届け")
        XCTAssertEqual(ready.status, NekoDisplayLocale.usesEnglish ? "Arrives January 1" : "1月1日にお届け")
        XCTAssertEqual(ready.progressTitle, ready.status)
        let unsure = try XCTUnwrap(AlbumMonthProgress(photos: (0..<5).map { photo($0, confident: false) }, now: now))
        XCTAssertFalse(unsure.ready)
        XCTAssertEqual(unsure.shelfLabel, NekoDisplayLocale.usesEnglish ? "Getting ready" : "準備中")
        XCTAssertFalse(unsure.status.contains("お届け"))
        XCTAssertEqual(unsure.progressTitle, empty.progressTitle)
        let mixed = MonthlyWindowBuilder.printCandidates([photo(1, confident: false), photo(2)])
        XCTAssertEqual(mixed, [photo(2)])
        XCTAssertTrue(MonthlyWindowBuilder.printCandidates([photo(1, confident: false)]).isEmpty)
    }

    @MainActor
    func testAlbumWindowOnlyUsesEligibleFinishedScenesInTheCurrentScope() throws {
        let calendar = Calendar.nekoGregorian
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 8)))
        let start = try XCTUnwrap(calendar.dateInterval(of: .month, for: now)?.start)
        let november = start.addingTimeInterval(-1)
        let hidden = [
            PhotoPresentation(localIdentifier: "possible", creationDate: november, isConfidentCat: false),
            PhotoPresentation(localIdentifier: "person", creationDate: november, albumContainsPerson: true),
            PhotoPresentation(localIdentifier: "empty", creationDate: november, detectedCatCount: 0),
            PhotoPresentation(localIdentifier: "waiting", creationDate: start, isLiked: true),
            PhotoPresentation(localIdentifier: "undated")
        ]
        let favorite = PhotoPresentation(localIdentifier: "favorite", creationDate: november, isLiked: true)
        let named = PhotoPresentation(localIdentifier: "named", creationDate: november)
        let assignments: [String: Set<String>] = ["named": ["cat"], "waiting": ["cat"]]
        XCTAssertEqual(AlbumPrototype.windowPhoto(in: hidden + [favorite, named], assignments: assignments, now: now), named)
        XCTAssertEqual(AlbumPrototype.windowPhoto(in: hidden + [favorite], assignments: assignments, now: now), favorite)
        XCTAssertNil(AlbumPrototype.windowPhoto(in: hidden, assignments: assignments, now: now))
    }

    func testFeaturedWindowPreparesOnlyTheBookDueToday() throws {
        let calendar = Calendar.nekoGregorian
        func date(_ month: Int, _ day: Int) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: day)))
        }
        let october = PhotoPresentation(localIdentifier: "annual", creationDate: try date(10, 14), isLiked: true)
        let november = PhotoPresentation(localIdentifier: "monthly", creationDate: try date(11, 8))
        let pending = PhotoPresentation(localIdentifier: "future", creationDate: try date(12, 1))
        let photos = [october, november, pending]
        func predicted(_ day: Int, photos: [PhotoPresentation]) throws -> PhotoPresentation? {
            AlbumPrototype.featuredWindow(photos: photos, assignments: ["future": ["cat"]],
                latestMonth: try date(11, 1), now: try date(12, day), deliverNow: false)
        }
        XCTAssertEqual(try predicted(5, photos: photos), november)
        XCTAssertEqual(try predicted(6, photos: photos), october)
        XCTAssertEqual(try predicted(6, photos: [november]), november)
        XCTAssertNil(try predicted(6, photos: [pending]))
    }

    #if DEBUG
    @MainActor
    func testFeaturedWindowDrawsOnFirstRenderAndNeverReusesAnotherCrop() async throws {
        let loader = PhotoAssetImageLoader(isAlbumWindow: true)
        let photo = PhotoPresentation(localIdentifier: "app-store-screenshot-fixture-1")
        let other = PhotoPresentation(localIdentifier: "app-store-screenshot-fixture-2")
        let crop = PhotoPresentation(localIdentifier: photo.localIdentifier,
                                     catBoundingBox: CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.3))
        // Compare the complete visible print on a known opaque backing, not
        // the alpha byte of an uncomposited 1px crop. Render before any task.
        @MainActor func printFor(_ target: PhotoPresentation) -> AlbumWindowPrint {
            AlbumWindowPrint(photo: target, annual: true, unit: 0.4, preview: loader)
        }
        @MainActor func pixels(_ print: AlbumWindowPrint?) throws -> Data {
            let backing = Color(red: 0.15, green: 0.22, blue: 0.31)
                .frame(width: 256, height: 256).overlay { if let print { print } }
            let renderer = ImageRenderer(content: backing)
            renderer.isOpaque = true
            let image = try XCTUnwrap(renderer.cgImage)
            var bytes = Data(count: 256 * 256 * 4)
            try bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
                let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 256, height: 256,
                    bitsPerComponent: 8, bytesPerRow: 256 * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: 256, height: 256))
            }
            return bytes
        }
        let cloth = try pixels(nil)
        XCTAssertEqual(try pixels(printFor(photo)), cloth)
        await loader.prepareWindow(photo)
        let ready = try XCTUnwrap(loader.windowImage(for: photo))
        XCTAssertTrue(printFor(photo).picture === ready)
        let visible = try pixels(printFor(photo))
        XCTAssertNotEqual(visible, cloth)
        XCTAssertNil(loader.windowImage(for: other))
        XCTAssertNil(printFor(other).picture)
        XCTAssertEqual(try pixels(printFor(other)), cloth)
        XCTAssertNil(loader.windowImage(for: crop))
        XCTAssertEqual(try pixels(printFor(crop)), cloth)
        XCTAssertTrue(loader.windowImage(for: photo) === ready)
        XCTAssertEqual(try pixels(printFor(photo)), visible)
        loader.cancel()
        XCTAssertNil(loader.windowImage(for: photo))
        XCTAssertNil(printFor(photo).picture)
        XCTAssertEqual(try pixels(printFor(photo)), cloth)
    }
    #endif

    @MainActor
    func testClothCoverMovesItsPhotoInsideWithoutDroppingTheExistingFirstPage() throws {
        let lead = PhotoPresentation(localIdentifier: "lead")
        let next = PhotoPresentation(localIdentifier: "next")
        let pages: [MonthlyStoryView.Page] = [
            .cover(lead, "むぎ"), .single(next), .stats(count: 2, companion: nil), .card([lead, next], "むぎ")
        ]
        let leaves = MonthlyBookView.leaves(from: pages, month: 11)
        XCTAssertEqual(leaves, [.cover("むぎ"), .photo(lead, nil), .photo(next, nil),
                                .nine([lead, next], "むぎ"), .colophon(count: 2, names: "むぎ")])
        let sample = try XCTUnwrap(AlbumFirstSpread(pages: pages, year: 2026, month: 11))
        XCTAssertEqual(sample.names, "むぎ")
        XCTAssertEqual(sample.photo, lead)
        XCTAssertNil(sample.caption)
        XCTAssertNil(AlbumFirstSpread(pages: [], year: 2026, month: 11))
        XCTAssertNil(AlbumFirstSpread(pages: [.single(next)], year: 2026, month: 11))
    }

    @MainActor
    func testShortMonthsOpenOnTheDatedPrintAndUseEverySceneOnce() throws {
        let calendar = Calendar.nekoGregorian
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: 1)))
        let february = try XCTUnwrap(calendar.date(byAdding: .month, value: 1, to: start))
        let builder = MonthlyWindowBuilder(timeZone: calendar.timeZone)
        for count in 1...4 {
            let photos = (1...count).map { day in
                PhotoPresentation(localIdentifier: "print-\(day)",
                                  creationDate: calendar.date(byAdding: .day, value: day - 1, to: start))
            }
            let input = Array(photos.reversed()) + [photos[0]]
            XCTAssertTrue(builder.buildCompletedCollection(from: input, through: start).letters.isEmpty)
            let works = builder.buildCompletedCollection(from: input, through: february).letters
            XCTAssertEqual(works.count, 1)
            let work = try XCTUnwrap(works.first)
            XCTAssertEqual(work.photos, photos)
            let sample = BookPreviewKey(letter: work, catPhotos: photos, assignments: [:], profileNames: [:])
            XCTAssertEqual(sample.offerLine.contains(NekoDisplayLocale.usesEnglish ? "Read the rest" : "続き"), count > 1)
            let pages = MonthlyStoryView.printPages(for: work.photos, names: "ねこ", assignments: [:], hashes: [:])
            let leaves = MonthlyBookView.leaves(from: pages, month: 1)
            XCTAssertEqual(leaves, photos.enumerated().map { index, photo in
                MonthlyBookView.Leaf.photo(photo, NekoDisplayLocale.usesEnglish ? "Jan \(index + 1)" : "1月\(index + 1)日")
            })
            let preview = try XCTUnwrap(AlbumFirstSpread(pages: pages, year: 2026, month: 1))
            XCTAssertEqual(preview.photo, photos[0])
            XCTAssertEqual(preview.caption, NekoDisplayLocale.usesEnglish ? "Jan 1" : "1月1日")
        }
    }

    @MainActor
    func testMonthlyPrintsIncludeEveryPickOnceBeforeTheUnchangedGrid() throws {
        let start = try XCTUnwrap(Calendar.nekoGregorian.date(from: DateComponents(year: 2026, month: 1, day: 1)))
        let photos = (0..<9).map { i in
            PhotoPresentation(localIdentifier: "photo-\(i)", creationDate: start.addingTimeInterval(Double(i * 300)))
        }
        XCTAssertTrue(MonthlyStoryView.printPages(for: [], names: "", assignments: [:], hashes: [:]).isEmpty)
        for count in 5...9 {
            let picked = Array(photos.prefix(count).reversed())
            var pages = MonthlyStoryView.printPages(for: picked, names: "ねこ", assignments: [:], hashes: [:])
            pages.append(.stats(count: 42, companion: nil))
            pages.append(.card(picked, "ねこ"))
            let leaves = MonthlyBookView.leaves(from: pages, month: 1)
            var printed: [PhotoPresentation] = []
            for leaf in leaves.dropFirst().dropLast(2) {
                switch leaf {
                case let .photo(photo, _): printed.append(photo)
                case let .pair(a, _, b, _): printed += [a, b]
                default: XCTFail("Unexpected leaf among the prints")
                }
            }
            XCTAssertEqual(printed, [picked[0]] + Array(photos.prefix(count - 1)), "count \(count)")
            XCTAssertEqual(AlbumFirstSpread(pages: pages, year: 2026, month: 1)?.photo, picked[0])
            XCTAssertEqual(Array(leaves.suffix(2)), [.nine(picked, "ねこ"), .colophon(count: 42, names: "ねこ")])
            guard case .photo = leaves[leaves.count - 3] else { return XCTFail("Expected a final solo print") }
        }
    }

    @MainActor
    func testMonthlyContinuationUsesOnlyOneMatchingPairInShootingOrder() throws {
        let start = try XCTUnwrap(Calendar.nekoGregorian.date(from: DateComponents(year: 2026, month: 1, day: 16, hour: 12)))
        func shot(_ id: String, _ seconds: Double) -> PhotoPresentation {
            PhotoPresentation(localIdentifier: id, creationDate: start.addingTimeInterval(seconds))
        }
        let lead = shot("lead", -600), a = shot("a", 0), b = shot("b", 3)
        let c = shot("c", 600), d = shot("d", 602), last = shot("end", 3600)
        let picked = [lead, last, d, a, c, b]
        let result = MonthlyStoryView.printPages(for: picked, names: "ねこ", assignments: [:],
                                                hashes: ["a": 0, "b": 0xFFFF, "c": 0, "d": 0xFFFF])
        XCTAssertEqual(result, [.cover(lead, "ねこ"), .single(a), .single(b), .pair(c, d), .single(last)])
        let normal: [MonthlyStoryView.Page] = [.cover(lead, "ねこ"), .trio(a, b, c), .single(d), .single(last)]
        let rejected: [[String: UInt64]] = [
            [:], ["a": 0, "b": 1], ["a": 0, "b": .max], ["b": 0, "c": 0xFFFF]
        ]
        for hashes in rejected {
            XCTAssertEqual(MonthlyStoryView.printPages(for: picked, names: "ねこ", assignments: [:], hashes: hashes), normal)
        }
        XCTAssertEqual(MonthlyStoryView.printPages(for: picked, names: "ねこ", assignments: ["a": ["one"], "b": ["two"]],
                                                   hashes: ["a": 0, "b": 0xFFFF]), normal)
    }

    @MainActor
    func testOnePrintCanUseAnotherShotFromTheSameDayButNeverLastYears() throws {
        func shot(_ id: String, year: Int = 2026) -> PhotoPresentation {
            let day = DateComponents(year: year, month: 1, day: 1)
            return PhotoPresentation(localIdentifier: id, creationDate: Calendar.nekoGregorian.date(from: day))
        }
        let first = shot("first"), next = shot("next"), otherYear = shot("old", year: 2025)
        let photos = [first, next, otherYear]
        var single = try XCTUnwrap(BookPrintSelection(month: "2026-01", body: [first], photos: photos, saved: nil))
        single.choose(otherYear.id, at: 0)
        XCTAssertNil(single.tokens)
        single.choose(next.id, at: 0)
        let tokens = try XCTUnwrap(single.tokens)
        XCTAssertEqual(BookPrintSelection(month: "2026-01", body: [first], photos: photos, saved: tokens)?.prints, [next])
        // A library selection can be narrowed while the book is closed.
        let reduced = try XCTUnwrap(BookPrintSelection(month: "2026-01", body: [first], photos: [first], saved: tokens))
        XCTAssertEqual(reduced.prints, [first])
        XCTAssertNil(reduced.tokens)
    }

    @MainActor
    func testYearChapterOrderKeepsSparseAndNewMonthsWithoutLosingPrints() {
        let chapters = BookMonthOrder.resolved([1, 1, 3, 7, 11], saved: "10,7,7,1,x")
        XCTAssertEqual(chapters, [7, 1, 3, 11])
        XCTAssertEqual(BookMonthOrder.moving(7, in: chapters, to: 3), [1, 3, 11, 7])
        XCTAssertEqual(BookMonthOrder.moving(11, in: chapters, to: 0), [11, 7, 1, 3])
        XCTAssertEqual(BookMonthOrder.moving(2, in: chapters, to: 1), chapters)
        XCTAssertEqual(BookMonthOrder.resolved([11], saved: "10,7,7,1,x"), [11])
    }

    @MainActor
    func testBookReplacementsSwapWithoutDuplicatesAndOnlyRestorePermittedPhotos() throws {
        let calendar = Calendar.nekoGregorian
        func shot(_ id: String, _ day: Int, month: Int = 9) -> PhotoPresentation {
            PhotoPresentation(localIdentifier: id, creationDate: calendar.date(from: DateComponents(year: 2026, month: month, day: day)))
        }
        let a = shot("original-a", 1), b = shot("original-b", 2), c = shot("replacement-c", 3)
        let other = shot("other-month", 1, month: 10)
        let photos = [a, b, c, other, c, PhotoPresentation(localIdentifier: "undated")]
        var chapter = try XCTUnwrap(BookPrintSelection(month: "2026-09", body: [a, b, other], photos: photos, saved: nil))
        XCTAssertEqual(chapter.candidates, [a, b, c])
        chapter.choose(other.id, at: 1)
        XCTAssertNil(chapter.tokens)
        chapter.choose(b.id, at: 0)
        XCTAssertEqual(chapter.prints, [b, a])
        chapter.choose(c.id, at: 1)
        let tokens = try XCTUnwrap(chapter.tokens)
        XCTAssertFalse(tokens.contains(c.id))
        let reopened = try XCTUnwrap(BookPrintSelection(month: "2026-09", body: [a, b], photos: photos, saved: tokens))
        XCTAssertEqual(reopened.prints, [b, c])
        let scoped = try XCTUnwrap(BookPrintSelection(month: "2026-09", body: [a, b], photos: [a, b], saved: tokens))
        XCTAssertEqual(scoped.prints, [b, a])
        XCTAssertNil(BookPrintSelection(month: "2026-09", body: [a, b], photos: [b], saved: tokens))
        chapter.reset()
        XCTAssertNil(chapter.tokens)
        XCTAssertEqual(chapter.prints, [a, b])
        let pair = MonthlyBookView.Leaf.pair(a, nil, b, nil)
        XCTAssertEqual(pair.replacing([a.id: c]), .pair(c, NekoDisplayLocale.usesEnglish ? "Sep 3" : "9月3日", b, NekoDisplayLocale.usesEnglish ? "Sep 2" : "9月2日"))
        let summary = MonthlyBookView.Leaf.nine([a, b], "猫")
        XCTAssertEqual(summary.replacing([a.id: c]), summary)
    }

    @MainActor
    func testReadingPositionSurvivesRescanAndFollowsTheSamePrint() {
        typealias Leaf = MonthlyBookView.Leaf
        let photos = (0..<6).map { PhotoPresentation(localIdentifier: String($0)) }
        let body = photos.map { Leaf.photo($0, nil) }
        let old: [Leaf] = [.cover("猫")] + body + [.nine(photos, "猫")]
        let new: [Leaf] = [.cover("ねこ"), .photo(photos[1], nil),
                           .pair(photos[2], nil, photos[3], nil), .nine(photos, "ねこ")]
        XCTAssertEqual(BookReadingPosition.updated(3, from: old, to: old), 3)
        XCTAssertEqual(BookReadingPosition.updated(3, from: old, to: new), 2)
        XCTAssertEqual(BookReadingPosition.updated(4, from: old, to: new), 2)
        XCTAssertEqual(BookReadingPosition.updated(1, from: old, to: new), 1)
        XCTAssertEqual(BookReadingPosition.updated(7, from: old, to: new), 3)
        XCTAssertEqual(BookReadingPosition.updated(3, from: old, to: []), 0)
        XCTAssertEqual(BookReadingPosition.updated(4, from: old, to: [body[0]]), 0)
    }

    @MainActor
    func testExportUsesEveryEditedPrintAndNoOldSummarySelection() async throws {
        typealias Leaf = MonthlyBookView.Leaf
        let photos = (0..<30).map { PhotoPresentation(localIdentifier: "photo-\($0)") }
        let old = PhotoPresentation(localIdentifier: "excluded")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 50, height: 60)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 50, height: 60))
        }
        for count in [1, 3, 5, 7, 8, 9, 30] {
            let edited = Array(photos.prefix(count).reversed())
            let body = edited.map { Leaf.photo($0, nil) }
            let pages = BookEdition.withHighlights(body + [.nine([old], "むぎ")])
            let highlights = BookEdition.highlights(pages)
            XCTAssertEqual(pages.last?.prints, highlights)
            XCTAssertEqual(highlights.count, min(count, 9))
            XCTAssertEqual(highlights.first, edited.first)
            XCTAssertEqual(highlights.last, edited.last)
            if count <= 9 { XCTAssertEqual(highlights, edited) }
            var requested: [String] = []
            let card = try await BookEditionRenderer.card(highlights) { id, _ in
                requested.append(id)
                return image
            }
            XCTAssertEqual(requested, highlights.map(\.id))
            XCTAssertFalse(requested.contains(old.id))
            XCTAssertGreaterThan(card.size.width, 0)
        }
    }

    @MainActor
    func testBookPDFPageCountReadingOrderAndFailureOnMissingPrint() async throws {
        typealias Leaf = MonthlyBookView.Leaf
        let a = PhotoPresentation(localIdentifier: "a")
        let b = PhotoPresentation(localIdentifier: "b")
        let book: [Leaf] = [.cover("猫"), .pair(b, nil, a, nil), .colophon(count: 2, names: "猫")]
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }
        var order: [String] = []
        var completed: [Int] = []
        let data = try await BookEditionRenderer.pdf(book, page: { _ in AnyView(Color.orange) }, load: { id, _ in
            order.append(id)
            return image
        }, progress: { completed.append($0) })
        XCTAssertEqual(order, ["b", "a"])
        XCTAssertEqual(completed, [1, 2, 3])
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider))
        XCTAssertEqual(document.numberOfPages, book.count)
        do {
            _ = try await BookEditionRenderer.pdf(book, page: { _ in AnyView(Color.orange) },
                load: { id, _ in id == "a" ? nil : image }, progress: { XCTAssertEqual($0, 1) })
            XCTFail("Missing prints must not be silently omitted")
        } catch let error as PhotoBookPDFExportError {
            XCTAssertEqual(error, .photosNotReadable)
        }
    }

    @MainActor
    func testReadingBookmarkSurvivesEmptyAndPartialLibrariesUntilANewTurn() {
        typealias Leaf = MonthlyBookView.Leaf
        let photos = (0..<5).map { PhotoPresentation(localIdentifier: String($0)) }
        let book: [Leaf] = [.cover("猫")] + photos.map { .photo($0, nil) } + [.nine(photos, "猫")]
        let reader = BookReadingPosition()
        for period in ["2026-10", "Y2026"] {
            let page = reader.selection(for: period, in: book)
            XCTAssertEqual(page.wrappedValue, 0)
            page.wrappedValue = 3
            let empty = reader.selection(for: period, in: [Leaf]())
            XCTAssertEqual(empty.wrappedValue, 0)
            empty.wrappedValue = 0
            let shorter = reader.selection(for: period, in: Array(book.prefix(2)))
            XCTAssertEqual(shorter.wrappedValue, 1)
            XCTAssertEqual(reader.selection(for: period, in: book).wrappedValue, 3)
            let moved: [Leaf] = [book[0], book[3], book[1], book[2], book[6]]
            XCTAssertEqual(reader.selection(for: period, in: moved).wrappedValue, 1)
            page.wrappedValue = 6
            XCTAssertEqual(reader.selection(for: period, in: moved).wrappedValue, 4)
            shorter.wrappedValue = 0
            XCTAssertEqual(reader.selection(for: period, in: book).wrappedValue, 0)
            page.wrappedValue = 2
        }
        XCTAssertEqual(BookReadingPosition().selection(for: "Y2026", in: book).wrappedValue, 0)
    }

    @MainActor
    func testBookPreviewsAreBoundedAndDropPhotosOutsideTheCurrentWindow() async {
        typealias Leaf = MonthlyBookView.Leaf
        let a = PhotoPresentation(localIdentifier: "a")
        let b = PhotoPresentation(localIdentifier: "b")
        let c = PhotoPresentation(localIdentifier: "c")
        let leaves: [Leaf] = [.cover("猫"), .photo(a, nil), .pair(b, nil, c, nil), .nine([a,b,c], "猫")]
        let nearby = BookReadingPosition.nearby(leaves, at: 0)
        XCTAssertEqual(nearby, ["a", "b", "c"])
        XCTAssertEqual(BookReadingPosition.nearby(leaves, at: 1), ["b", "c", "a"])
        XCTAssertEqual(BookReadingPosition.nearby(leaves, at: 4), [])
        let previews = BookPhotoPreviews()
        await previews.warm(nearby) { id in id == "c" ? nil : UIImage() }
        XCTAssertEqual(Set(previews.images.keys), ["a", "b"])
        let original = previews.images["b"]
        await previews.warm(["b", "c"]) { _ in UIImage() }
        XCTAssertTrue(previews.images["b"] === original)
        XCTAssertEqual(Set(previews.images.keys), ["b", "c"])
        await previews.warm([]) { _ in UIImage() }
        XCTAssertTrue(previews.images.isEmpty)
    }

    @MainActor
    func testAnnualCoverOnlyLowercasesGeneratedDescriptions() {
        let named = AlbumPrototype.bookNames(for: [], assignments: [:], profileNames: ["cat": "My cats"])
        XCTAssertEqual(named.standalone, "My cats")
        XCTAssertEqual(named.inSentence, "My cats")
        let unnamed = AlbumPrototype.bookNames(for: [], assignments: [:], profileNames: [:])
        XCTAssertEqual(unnamed.inSentence, NekoDisplayLocale.usesEnglish
                       ? unnamed.standalone.lowercased() : unnamed.standalone)
    }

    @MainActor
    func testAnnualBooksKeepQuietMonthsAndBoundBusyOnes() throws {
        let calendar = Calendar.nekoGregorian
        func shots(_ month: Int, _ count: Int) -> [PhotoPresentation] {
            (1...count).map { day in
                let parts = DateComponents(year: 2026, month: month, day: day)
                return PhotoPresentation(localIdentifier: "\(month)-\(day)", creationDate: calendar.date(from: parts))
            }
        }
        let arrival = try XCTUnwrap(AlbumPrototype.yearArrivalDate(2026))
        func years(_ photos: [PhotoPresentation]) -> [Int] {
            AlbumPrototype.arrivedYears(from: photos, now: arrival, deliverNow: false)
        }
        let one = shots(1, 1)
        XCTAssertEqual(years(one + one), [])
        XCTAssertEqual(years(shots(1, 9)), [2026])
        let two = one + shots(10, 1)
        XCTAssertEqual(AlbumPrototype.arrivedYears(from: two, now: arrival.addingTimeInterval(-1), deliverNow: false), [])
        XCTAssertEqual(years(two), [2026])
        let quiet = AlbumPrototype.yearPages(2026, photos: two + shots(4, 3))
        XCTAssertEqual(quiet.map(\.month), [1, 4, 4, 4, 10])
        let monthly = (1...12).flatMap { shots($0, 1) }
        let sparse = AlbumPrototype.yearPages(2026, photos: monthly + monthly)
        XCTAssertEqual(sparse.map(\.month), Array(1...12))
        XCTAssertEqual(sparse.flatMap(\.photos), monthly)
        let busy = (1...12).flatMap { shots($0, 5) }
        let pages = AlbumPrototype.yearPages(2026, photos: busy)
        XCTAssertEqual(pages, AlbumPrototype.yearPages(2026, photos: Array(busy.reversed())))
        XCTAssertEqual(pages.count, 16)
        XCTAssertEqual(Set(pages.map(\.month)), Set(1...12))
        XCTAssertTrue(pages.allSatisfy { (1...4).contains($0.photos.count) })
        let ids = pages.flatMap(\.photos).map(\.localIdentifier)
        XCTAssertEqual(ids.count, 30)
        XCTAssertEqual(Set(ids).count, 30)
    }

    @MainActor
    func testAnnualSampleUsesFirstEligibleMonthInReaderOrder() throws {
        func shot(_ year: Int, _ month: Int, confident: Bool = true) -> PhotoPresentation {
            PhotoPresentation(localIdentifier: "\(year)-\(month)",
                              creationDate: Calendar.nekoGregorian.date(from: DateComponents(year: year, month: month, day: 8)),
                              isConfidentCat: confident)
        }
        let march = shot(2026, 3)
        let photos = [shot(2026, 11), shot(2025, 1), shot(2026, 2, confident: false), march]
        let months = AlbumPrototype.yearPages(2026, photos: photos)
        XCTAssertEqual(months.map { $0.month }, [3, 11])
        let key = YearStoryPreparationKey(year: 2026, catPhotos: photos, assignments: [:], profileNames: [:])
        let sample = try XCTUnwrap(AlbumFirstSpread(year: key))
        XCTAssertEqual(sample.photo, march)
        XCTAssertEqual(sample.caption, NekoDisplayLocale.usesEnglish ? "March" : "3月")
        XCTAssertNil(sample.month)
        XCTAssertNil(AlbumFirstSpread(year: .init(year: 2024, catPhotos: photos, assignments: [:], profileNames: [:])))
    }

    @MainActor
    func testRetainedWorkExceptionDoesNotGrantCurrentPlus() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let arrival = now.addingTimeInterval(-100)
        let history = PlusWorkHistory(periods: [.init(originalID: 1,
            start: arrival.addingTimeInterval(-10), end: arrival.addingTimeInterval(10))])
        var expired = MembershipAccessContext(enforcementEnabled: true, personal: .inactive, workHistory: history)
        XCTAssertEqual(expired.workDecision(arrival: arrival, now: now), .allowed)
        XCTAssertEqual(expired.workDecision(arrival: now, now: now), .membershipRequired)
        let unverified = MembershipAccessContext(enforcementEnabled: true, personal: .inactive)
        XCTAssertEqual(unverified.workDecision(arrival: arrival, now: now), .verificationRequired)
        XCTAssertEqual(expired.decision(for: .createOwnWindow, now: now), .membershipRequired)
        XCTAssertEqual(expired.decision(for: .openGrowingSummary, now: now), .membershipRequired)
        // 11/13: a new memo is free, with or without Plus.
        XCTAssertEqual(expired.decision(for: .createPersonalMemo, now: now), .allowed)
        let active = MembershipAccessContext(enforcementEnabled: true,
            personal: .verified(validUntil: now.addingTimeInterval(60)))
        XCTAssertEqual(active.workDecision(arrival: arrival.addingTimeInterval(-1000), now: now), .allowed)
        let revoked = PlusWorkHistory(periods: [.init(originalID: 1,
            start: arrival.addingTimeInterval(-10), end: now, revoked: true)])
        expired.workHistory = revoked
        XCTAssertEqual(expired.workDecision(arrival: arrival, now: now), .membershipRequired)
    }

    @MainActor
    func testEligibleTrialOfferStatesStoreKitDerivedEndDate() {
        let calendar = Calendar.nekoGregorian
        let end = calendar.date(from: DateComponents(year: 2027, month: 1, day: 8))!
        let eligible = MembershipOfferPresentation.monthly(displayPrice: "¥980", trialPeriod: "14日間",
            isPreview: true, trialEnd: end)
        XCTAssertEqual(eligible.renewalText, "1月8日まで無料。以降は1か月ごとに自動更新されます。無料期間が終わる24時間前までに解約すれば、料金はかかりません。")
        XCTAssertEqual(eligible.purchaseTitle, "14日間無料で試す")
        XCTAssertEqual(eligible.afterTrialText, "その後 月額¥980（自動更新）")
        let ineligible = MembershipOfferPresentation.monthly(displayPrice: "¥980", trialPeriod: nil,
            isPreview: true, trialEnd: end)
        XCTAssertNil(ineligible.trialText)
        XCTAssertFalse(ineligible.renewalText.contains("まで無料"))
    }

    @MainActor
    func testGroupPhotoReplayDoesNotCreateANewLocalPhoto() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = GroupWindowLocalPhotoStore(root: root, keychain: { nil })
        let jpeg = Data([1, 2, 3])
        func entry(_ id: String, at time: TimeInterval) -> GroupWindowLocalPhotoStore.Entry {
            .init(id: id, senderParticipantID: "sender", senderDisplayName: "合成",
                  createdAt: Date(timeIntervalSince1970: time), isHidden: false, isOwn: false)
        }
        try await store.save(entry("original", at: 1), jpeg: jpeg, windowID: "window", verifiedMomentID: "sender-photo-id")
        let reopened = GroupWindowLocalPhotoStore(root: root, keychain: { nil })
        try await reopened.save(entry("relay-replay", at: 2), jpeg: jpeg, windowID: "window", verifiedMomentID: "sender-photo-id")
        let beforeRemoval = await reopened.entries(windowID: "window")
        XCTAssertEqual(beforeRemoval.map(\.id), ["original"])
        try await reopened.remove(photoID: "original", windowID: "window")
        try await reopened.save(entry("after-removal", at: 3), jpeg: jpeg, windowID: "window", verifiedMomentID: "sender-photo-id")
        try await reopened.save(entry("different-send", at: 4), jpeg: jpeg, windowID: "window", verifiedMomentID: "different-sender-id")
        try await reopened.save(entry("other-window", at: 5), jpeg: jpeg, windowID: "other-window", verifiedMomentID: "sender-photo-id")
        let current = await reopened.entries(windowID: "window")
        let other = await reopened.entries(windowID: "other-window")
        XCTAssertEqual(current.map(\.id), ["different-send"])
        XCTAssertEqual(other.map(\.id), ["other-window"])
    }

    @MainActor
    func testHostModuleAndSyntheticImageRoundTrip() throws {
        // Establish the app-hosted renderer test harness, not a product snapshot.
        XCTAssertFalse(EvacuationDestination().canConfirm)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32), format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
            UIColor.black.setFill()
            UIBezierPath(ovalIn: CGRect(x: 8, y: 8, width: 16, height: 16)).fill()
        }
        let decoded = try XCTUnwrap(UIImage(data: XCTUnwrap(image.pngData())))
        XCTAssertEqual(decoded.cgImage?.width, 32)
        XCTAssertEqual(decoded.cgImage?.height, 32)
    }
}


// Exercise the actual export paths with disposable records, no account or Photos library.
extension OutputHarnessTests {
    @MainActor
    private func scratchDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @MainActor
    private func sampleJPEG() throws -> Data {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        return try XCTUnwrap(image.jpegData(compressionQuality: 0.9))
    }

    @MainActor
    func testFamilyHandoffDifferentDatesSurviveSaveAndReachTheRightPDFTable() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CareHandoffStore(directory: directory, allowsCandidateRefresh: false)
        var a = CareCat()
        a.name = "Milo"
        a.familyContext = CareHandoffContext(recipient: "Sitter A", period: "Jan 15–17, 2027")
        var b = CareCat()
        b.name = "Luna"
        b.familyContext = CareHandoffContext(recipient: "Sitter B", period: "Jan 21–22, 2027")
        XCTAssertTrue(store.update {
            $0.schemaVersion = 2
            $0.cats = [a, b]
            $0.request = "PRIVATE-HOUSEHOLD"
            $0.period = "1/3-5"
        })
        XCTAssertTrue(store.update {
            $0.setRequestText("Jan 24–25, 2027", \.period, \.period, chosen: [b.id])
        })
        let reopened = CareHandoffStore(directory: directory, allowsCandidateRefresh: false)
        let single = try reopened.shareRecord(CareHandoffDisclosure(catIDs: [b.id]))
        XCTAssertFalse(single.plainText.contains("Sitter A"))
        XCTAssertFalse(single.plainText.contains("PRIVATE-HOUSEHOLD"))
        XCTAssertTrue(single.plainText.contains("Jan 24–25, 2027"))
        let both = try NekoOutput.$language.withValue("ja") {
            try reopened.shareRecord(CareHandoffDisclosure(catIDs: [a.id, b.id]))
        }
        XCTAssertNil(both.householdRequest)
        reopened.recordMade(health: false, contacts: false, household: both.householdRequest)
        XCTAssertNil(reopened.plan.lastMadeAt)
        XCTAssertEqual(reopened.plan.request, "PRIVATE-HOUSEHOLD")
        let table = try XCTUnwrap(both.checkTable)
        XCTAssertEqual(table.rowsByCat.map { $0.count }, [3, 2])
        let pdf = try CareHandoffExporter.create(both, pdf: true)
        defer { CareHandoffExporter.remove(pdf.directory) }
        let document = try XCTUnwrap(PDFDocument(url: try XCTUnwrap(pdf.files.first)))
        let last = try XCTUnwrap(document.page(at: document.pageCount - 1)?.string)
        let compact = last.filter { !$0.isWhitespace }
        let parts = compact.components(separatedBy: "Luna")
        XCTAssertEqual(parts.count, 2)
        XCTAssertTrue(parts[0].contains("Milo") && parts[0].contains("1/15") && parts[0].contains("1/17"))
        XCTAssertFalse(parts[0].contains("1/24"))
        let second = try XCTUnwrap(parts.last)
        XCTAssertTrue(second.contains("1/24") && second.contains("1/25"))
        XCTAssertFalse(second.contains("1/15"))
        XCTAssertFalse(document.string?.contains("PRIVATE-HOUSEHOLD") ?? true)
    }

    @MainActor
    func testEvacuationLabelsAndUnreadableProofs() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = EvacuationStore(directory: directory, allowsCandidateRefresh: false)
        var place = EvacuationDestination()
        place.name = "病院"
        place.address = "Test Street"
        XCTAssertTrue(store.update { $0.destinations = [place] })
        let pdf = try NekoOutput.$language.withValue("en") {
            try EvacuationExporter.createBook(store.bookRecords())
        }
        defer { EvacuationExporter.remove(pdf.directory) }
        let doc = try XCTUnwrap(PDFDocument(url: try XCTUnwrap(pdf.files.first)))
        let content = try XCTUnwrap(doc.string).filter { !$0.isWhitespace }
        XCTAssertTrue(content.contains("病院"))
        XCTAssertTrue(content.contains("TestStreet"))

        let day = try XCTUnwrap(CatCareDay(year: 2026, month: 12, day: 1))
        var cat = CatCareRecord(catID: UUID())
        cat.vaccinations = [.init(kind: "A", givenOn: day, editedAt: Date(), editedBy: "fixture")]
        XCTAssertTrue(try EvacuationStore.proofImages(for: cat, includeProofs: true) { _ in
            XCTFail("No certificate was selected")
            return nil
        }.isEmpty)
        let url = directory.appendingPathComponent(UUID().uuidString + ".jpg")
        cat.vaccinations[0].proof = .init(fileName: url.lastPathComponent, sourceAssetID: nil)
        XCTAssertTrue(try EvacuationStore.proofImages(for: cat, includeProofs: false) { _ in
            XCTFail("A private proof must never be opened")
            return nil
        }.isEmpty)
        XCTAssertThrowsError(try EvacuationStore.proofImages(for: cat, includeProofs: true) { _ in nil })
        try Data([0, 1, 2]).write(to: url)
        XCTAssertThrowsError(try EvacuationStore.proofImages(for: cat, includeProofs: true) { _ in url }) { error in
            guard case EvacuationStorageError.proofUnavailable = error else { return XCTFail("Unexpected error: \(error)") }
        }
        try sampleJPEG().write(to: url)
        let proofs = try EvacuationStore.proofImages(for: cat, includeProofs: true) { _ in url }
        XCTAssertEqual(proofs.count, 1)
    }

    @MainActor
    func testVeterinaryDocumentsKeepBothRoundedWeightsAndRejectCorruptPhoto() async throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = VeterinaryVisitStore(directory: directory)
        let id = UUID()
        var visit = try await store.current(catID: id, catName: "Milo") { commit in try commit() }
        for (iso, grams) in [("2026-12-01", 4200), ("2026-12-10", 4201)] {
            let weight = PhotoMemoWeight(value: .init(grams: grams, measuredOn: iso, catName: "Milo"), catID: id)
            let note = PhotoMemoryNote(text: "", updatedAt: Date(), revision: UUID().uuidString, weight: weight)
            let source = PhotoMemoryNoteRecord(photoIdentifier: UUID().uuidString, note: note)
            visit = try await store.add(source: source, jpeg: nil, to: visit.id,
                                        expectedRevision: visit.revision, confirmedTarget: true)
        }
        let blocks = try await VeterinaryMemoExporter.records(for: visit, store: store, videos: [:])
        let pdf = try VeterinaryMemoExporter.create(name: visit.catName, blocks: blocks, pdf: true)
        defer { CareHandoffExporter.remove(pdf.directory) }
        let doc = try XCTUnwrap(PDFDocument(url: try XCTUnwrap(pdf.files.first)))
        let content = try XCTUnwrap(doc.string).filter { !$0.isWhitespace }
        for iso in ["2026-12-01", "2026-12-10"] {
            XCTAssertTrue(content.contains(DayText.japanese(iso).filter { !$0.isWhitespace }))
        }
        let png = try VeterinaryMemoExporter.create(name: visit.catName, blocks: blocks, pdf: false)
        defer { CareHandoffExporter.remove(png.directory) }
        XCTAssertFalse(png.files.isEmpty)
        XCTAssertTrue(png.files.allSatisfy { UIImage(contentsOfFile: $0.path) != nil })

        let note = PhotoMemoryNote(text: "Selected photo", updatedAt: Date(), revision: UUID().uuidString)
        let source = PhotoMemoryNoteRecord(photoIdentifier: UUID().uuidString, note: note)
        visit = try await store.add(source: source, jpeg: try sampleJPEG(), to: visit.id,
                                    expectedRevision: visit.revision, confirmedTarget: true)
        let file = try XCTUnwrap(visit.entries.compactMap(\.photoFile).first)
        let photo = directory.appendingPathComponent(file)
        _ = try await VeterinaryMemoExporter.records(for: visit, store: store, videos: [:])
        try Data([0, 1, 2]).write(to: photo)
        do {
            _ = try await VeterinaryMemoExporter.records(for: visit, store: store, videos: [:])
            XCTFail("Unreadable photos must stop the export")
        } catch VeterinaryVisitError.storage { }
        try sampleJPEG().write(to: photo)
        _ = try await VeterinaryMemoExporter.records(for: visit, store: store, videos: [:])
    }
}
