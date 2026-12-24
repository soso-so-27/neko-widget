import Foundation

// Usage counts (spec 11/7): the payload, day keys, buckets, the closed name
// list and the 7-day window, against NekoWidget/Services/UsageReport.swift.

private func require(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String) {
    guard condition() else { fatalError(message()) }
}

@main
private struct UsageReportVerifier {
    static func main() throws {
        // Only a matching preference and local file can restore permission.
        let permission = UsagePermission(revision: UUID())
        let persistent = permission.revision.uuidString
        let fresh = UsageConsentRecord(revision: permission.revision, ledger: UsageLedger())
        let encoded = try JSONEncoder().encode(fresh)
        let legacy = try JSONEncoder().encode(UsageLedger())
        require(UsageConsentRecord.restore(preference: nil, data: encoded) == nil, "no opt-in")
        require(UsageConsentRecord.restore(preference: persistent, data: nil) == nil, "restored preference alone")
        require(UsageConsentRecord.restore(preference: persistent, data: legacy) == nil, "legacy counts")
        require(UsageConsentRecord.restore(preference: persistent, data: Data()) == nil, "corrupt data")
        require(UsageConsentRecord.restore(preference: persistent, data: encoded)?.ledger == fresh.ledger, "relaunch")
        let next = UsagePermission(revision: UUID())
        require(UsageConsentRecord.restore(preference: next.revision.uuidString, data: encoded) == nil, "stale queue")
        let completed = UUID()
        require(permission.start(completed) { { fatalError("cancelled a completed request") } }, "starts once")
        permission.finish(completed)
        let cancelled = DispatchSemaphore(value: 0)
        require(permission.start(UUID()) { { cancelled.signal() } }, "pending request")
        permission.revoke()
        permission.revoke()
        require(cancelled.wait(timeout: .now()) == .success, "cancel pending")
        require(cancelled.wait(timeout: .now()) == .timedOut, "cancel only once")
        require(!permission.start(UUID()) { fatalError("ran a stale send") }, "withdrawal")
        let expired = UUID()
        require(next.start(expired) { { cancelled.signal() } }, "fresh consent")
        next.finish(expired, cancel: true)
        require(cancelled.wait(timeout: .now()) == .success, "background timeout")

        // Names: exactly the spec's list plus app_opened, one per Plus entry.
        let fixed: Set<String> = [
            "first_open", "trial_ready", "trial_tapped", "trial_verified",
            "app_opened", "onboarding_completed", "photo_access_granted", "cats_found", "widget_guide_opened",
            "album_work_opened", "seasonal_movie_opened", "nine_exported", "showcase_opened",
            "photo_favorited", "photo_memo_written", "related_photos_opened",
            "mado_tab_empty", "mado_tab_populated", "mado_create_opened", "mado_create_submitted", "nowa_opened",
            "mado_camera_tapped", "mado_library_tapped", "mado_camera_delivered", "mado_library_delivered",
            "mado_opened", "mado_photo_sent", "mado_heart", "official_window_started", "mado_cloudy_cleared",
            "cat_care_edited", "tool_care_handoff", "tool_vet_visit", "tool_lost_cat", "tool_evacuation",
            "mado_created", "mado_invite_shared", "mado_joined",
            "family_created", "family_invite_shared", "family_joined", "app_recommended",
            "plus_restored", "autosave_started",
        ]
        // 11/13: a new memo is free, so it is no Plus entry.
        let entries = ["onboarding", "monthly-summary", "create-window",
                       "continue-window", "create-family", "continue-family", "preservation", "settings"]
        require(Set(UsagePlusEntry.allCases.map(\.rawValue)) == Set(entries), "Plus entry names")
        let expected = fixed.union(entries.map { "plus_offer_shown." + $0 }).union(entries.map { "plus_purchased." + $0 })
        let purchaseNames = entries.flatMap { entry in
            ["tapped", "completed", "cancelled", "pending", "failed"].map { "plus_purchase_" + $0 + "." + entry }
        }
        require(expected.union(purchaseNames).count <= 100, "A complete day fits the original ingestion limit")
        require(UsageEvent.allNames == expected.union(purchaseNames), "Event names must be exactly the spec's list")
        require(UsageEvent.all.count == expected.union(purchaseNames).count, "Every event has its own name")
        for name in UsageEvent.allNames {
            require(name.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "_" || $0 == "-" || $0 == ".") },
                    "Short ASCII names only: \(name)")
        }

        // Buckets.
        require([0, 1, 2, 3, 9].map(UsageState.catsBucket) == ["0", "1", "2", "3+", "3+"], "cats buckets")
        require([0, 1, 2, 3, 40].map(UsageState.windowsBucket) == ["0", "1-2", "1-2", "3+", "3+"], "windows buckets")
        require(UsageState.catsBucket(-1) == "0" && UsageState.windowsBucket(-1) == "0", "negative counts")

        // Day keys: the device's local day, Gregorian digits.
        let tokyo = UsageDayKey.calendar(timeZone: TimeZone(identifier: "Asia/Tokyo")!)
        let utc = UsageDayKey.calendar(timeZone: TimeZone(identifier: "UTC")!)
        let lateUTC = ISO8601DateFormatter().date(from: "2026-11-06T16:30:00Z")!
        require(UsageDayKey.string(for: lateUTC, calendar: tokyo) == "2026-11-07", "Tokyo day")
        require(UsageDayKey.string(for: lateUTC, calendar: utc) == "2026-11-06", "UTC day")
        require(UsageDayKey.days(from: "2026-10-31", to: "2026-11-07", calendar: tokyo) == 7, "day difference across a month")
        require(UsageDayKey.days(from: "2026-11-7", to: "2026-11-07", calendar: tokyo) == nil, "malformed key")
        require(UsageDayKey.days(from: "2026-02-30", to: "2026-11-07", calendar: tokyo) == nil, "impossible date")

        // Ledger: counting, once-a-day app_opened, batches, the 7-day window.
        var ledger = UsageLedger()
        let today = "2026-11-07"
        for day in ["2026-10-30", "2026-10-31", "2026-11-06", today] {
            ledger.markOpened(day: day)
            ledger.markOpened(day: day)
            ledger.record(.madoPhotoSent, day: day)
        }
        ledger.record(.plusOfferShown(.settings), day: "2026-11-06")
        ledger.record(.plusOfferShown(.settings), day: "2026-11-06")
        let batchBefore = ledger.days.first { $0.day == "2026-11-06" }!.batch
        let pendingBeforePrune = ledger.pending(today: today, calendar: tokyo).map(\.day)
        require(pendingBeforePrune == ["2026-10-31", "2026-11-06"], "Only earlier days within 7 are sent: \(pendingBeforePrune)")
        ledger.prune(today: today, calendar: tokyo)
        require(ledger.days.map(\.day).sorted() == ["2026-10-31", "2026-11-06", today], "Days older than 7 are dropped")
        let yesterday = ledger.days.first { $0.day == "2026-11-06" }!
        require(yesterday.batch == batchBefore, "A day keeps one batch")
        require(yesterday.counts == ["app_opened": 1, "mado_photo_sent": 1, "plus_offer_shown.settings": 2], "counts")
        require(Set(ledger.days.map(\.batch)).count == ledger.days.count, "Each day has its own batch")

        // A stored file with an unknown name, a repeated day or a bad bucket.
        let stored = """
        {"days":[{"day":"2026-11-06","batch":"\(UUID().uuidString)","counts":{"app_opened":1,"photo_name":3,"mado_heart":0}},
                 {"day":"2026-11-06","batch":"\(UUID().uuidString)","counts":{"mado_heart":2}}]}
        """
        let decoded = try JSONDecoder().decode(UsageLedger.self, from: Data(stored.utf8))
        require(decoded.days.count == 1 && decoded.days[0].counts == ["app_opened": 1], "Unknown names are dropped on load")
        let badState = #"{"plus":true,"widget":true,"cats":"4","windows":"0","family":false,"photoAccess":"full"}"#
        require((try? JSONDecoder().decode(UsageState.self, from: Data(badState.utf8))) == nil, "Only bucketed states load")

        // Payload: exactly the spec's fields; the batch is the only identifier.
        let state = UsageState(plus: true, widget: false, catCount: 4, windowCount: 1, family: true, photoAccess: .limited)
        var unsent = yesterday
        unsent.counts["somebody's cat"] = 5
        let payload = UsagePayloadCheck.payload(unsent, state: state)
        let json = try JSONSerialization.jsonObject(with: try payload.body()) as! [String: Any]
        require(Set(json.keys) == ["schema", "day", "batch", "app", "os", "state", "counts"], "Payload fields: \(json.keys)")
        require(json["schema"] as? Int == 1 && json["day"] as? String == "2026-11-06", "schema and day")
        require(json["batch"] as? String == yesterday.batch.uuidString.lowercased(), "batch is the day's UUID")
        require(json["app"] as? String == "1.0 (343)" && json["os"] as? String == "18", "app and os")
        let sentState = json["state"] as! [String: Any]
        require(Set(sentState.keys) == ["plus", "widget", "cats", "windows", "family", "photoAccess"], "state fields")
        require(sentState["cats"] as? String == "3+" && sentState["windows"] as? String == "1-2"
                && sentState["photoAccess"] as? String == "limited", "state buckets")
        let counts = json["counts"] as! [String: Int]
        require(Set(counts.keys).isSubset(of: UsageEvent.allNames), "Only known names are sent")
        require(counts["somebody's cat"] == nil, "An unknown name never leaves")

        // A sent day is removed only with its own batch.
        var afterSend = ledger
        afterSend.remove(day: "2026-11-06", batch: UUID())
        require(afterSend.days.contains { $0.day == "2026-11-06" }, "Another batch does not remove the day")
        afterSend.remove(day: "2026-11-06", batch: yesterday.batch)
        require(!afterSend.days.contains { $0.day == "2026-11-06" }, "The sent day is removed")

        // くもりのまど clears (11/23): once each, on the day of the clear.
        var cloudy = UsageLedger()
        let noon = ISO8601DateFormatter().date(from: "2026-11-07T03:00:00Z")!
        let earlier = noon.addingTimeInterval(-86_400)
        cloudy.recordCloudyClears([earlier], now: noon, calendar: tokyo)
        require(cloudy.days.isEmpty && cloudy.cloudyClearedThrough == noon,
                "the first look only sets the mark; earlier clears are not counted")
        let lateNight = ISO8601DateFormatter().date(from: "2026-11-07T14:59:00Z")!  // 23:59 JST
        let nextMorning = ISO8601DateFormatter().date(from: "2026-11-07T23:00:00Z")!  // 11/8 08:00 JST
        let future = nextMorning.addingTimeInterval(3_600)
        cloudy.recordCloudyClears([earlier, lateNight, nextMorning, future], now: nextMorning, calendar: tokyo)
        cloudy.recordCloudyClears([earlier, lateNight, nextMorning], now: nextMorning.addingTimeInterval(60), calendar: tokyo)
        func cleared(_ day: String) -> Int? { cloudy.days.first { $0.day == day }?.counts["mado_cloudy_cleared"] }
        require(cleared("2026-11-07") == 1 && cleared("2026-11-08") == 1,
                "each clear once, on its own local day, never twice")
        cloudy.recordCloudyClears([earlier, lateNight, nextMorning, future], now: future, calendar: tokyo)
        require(cleared("2026-11-08") == 2 && cloudy.cloudyClearedThrough == future, "a later time waits until it has passed")
        let reloaded = try JSONDecoder().decode(UsageLedger.self, from: try JSONEncoder().encode(cloudy))
        require(reloaded == cloudy, "the mark is saved with the counts")
        var reloadedAgain = reloaded
        reloadedAgain.recordCloudyClears([earlier, lateNight, nextMorning, future], now: future, calendar: tokyo)
        require(reloadedAgain == cloudy, "after a restart the same clears are not counted again")
        let cloudyPayload = UsagePayloadCheck.payload(cloudy.days.first { $0.day == "2026-11-08" }!, state: state)
        let cloudyJSON = try JSONSerialization.jsonObject(with: try cloudyPayload.body()) as! [String: Any]
        require((cloudyJSON["counts"] as! [String: Int]) == ["mado_cloudy_cleared": 2], "only the count leaves")

        // First reaches: exclude upgrades, repeated impressions and restores.
        var path = UsageLedger()
        path.record(.plusOfferShown(.settings), day: today)
        require(path.snapshot(for: path.days[0], app: "1.0 (343)", os: "18") == nil, "existing install")
        path = UsageLedger()
        let pilot = UsageLedger.measuredBuild
        path.record(.firstOpen, day: today, openingApp: pilot)
        path.markOpened(day: today)
        path.record(.onboardingCompleted, day: today)
        path.record(.trialVerified, day: today)
        let opening = path.snapshot(for: path.days[0], app: pilot, os: "18")!
        let openingJSON = try JSONSerialization.jsonObject(with: try opening.body()) as! [String: Any]
        require(Set(openingJSON.keys) == ["schema", "day", "batch", "app", "os", "counts"], "no state or install key")
        require(opening.counts == ["first_open": 1, "onboarding_completed": 1], "no tap, no funnel conversion")
        path = try JSONDecoder().decode(UsageLedger.self, from: try JSONEncoder().encode(path))
        path.remove(day: today, batch: path.days[0].batch)
        let second = "2026-11-08"
        path.markOpened(day: second)
        path.record(.onboardingCompleted, day: second)
        path.record(.plusOfferShown(.settings), day: second)
        path.record(.plusOfferShown(.monthlySummary), day: second)
        path.record(.trialReady, day: second)
        path.record(.trialTapped, day: second)
        let tap = path.snapshot(for: path.days[0], app: pilot, os: "18")!
        require(tap.batch != opening.batch && tap.counts == ["returned": 1, "offer_seen": 1,
                "trial_ready": 1, "trial_tapped": 1], "distinct day, first reaches only")
        path.record(.trialVerified, day: second)
        require(path.snapshot(for: path.days[0], app: pilot, os: "18")!.counts["trial_verified"] == 1,
                "a confirmed trial follows its tap")
        path.prune(today: "2026-12-01", calendar: tokyo)
        path.record(.trialTapped, day: "2026-12-01")
        require(path.snapshot(for: path.days[0], app: pilot, os: "18") == nil, "no repeated stage after pruning")

        // Review prompt (11/10): 3 西暦 days kept, then once; free users reach it.
        var japanese = Calendar(identifier: .japanese); japanese.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        require(ReviewPromptPolicy.dayKey(lateUTC, calendar: .nekoGregorian(in: japanese)) == "2026-11-07",
                "review days are 西暦 on a 和暦 iPhone")
        require(ReviewPromptPolicy.adding("2026-11-07", to: ["2026-11-07"]) == nil, "the same day is not written again")
        require(ReviewPromptPolicy.adding("2026-11-08", to: ["2026-11-07"]) == ["2026-11-07", "2026-11-08"], "a new day is kept")
        let three = ["2026-11-01", "2026-11-03", "2026-11-07"]
        require(ReviewPromptPolicy.adding("2026-11-09", to: three) == nil, "nothing is written after 3 days")
        func may(_ days: [String], widget: Bool = true, onboarding: Bool = true, photo: Bool = false,
                 book: Bool = false, session: Bool = false) -> Bool {
            ReviewPromptPolicy.mayAskAfterPhoto(usedDays: days, widgetPlaced: widget, onboardingDone: onboarding,
                                                askedAfterPhoto: photo, askedAfterMonthlyBook: book,
                                                askedThisSession: session)
        }
        require(may(three), "3 days, a widget: may ask")
        require(!may(Array(three.prefix(2))), "2 days: not yet")
        require(!may(["2026-11-07", "2026-11-07", "2026-11-07"]), "one day three times is one day")
        require(!may(three, widget: false), "no widget: no prompt")
        require(!may(three, onboarding: false), "never during onboarding")
        require(!may(three, photo: true), "asked after a photo once, ever")
        require(!may(three, book: true), "the monthly book already asked")
        require(!may(three, session: true), "once per launch")
        // 12/25: a day the cloudy window was cleared in the Widget counts too.
        let withClear = ReviewPromptPolicy.usedDays(["2026-11-01"], clearedAt: [lateUTC, lateUTC],
                                                    calendar: .nekoGregorian(in: japanese))
        require(withClear == ["2026-11-01", "2026-11-07", "2026-11-07"], "cleared times become 西暦 days")
        require(!may(withClear), "one app day and one cleared day are two days")
        require(may(ReviewPromptPolicy.usedDays(Array(three.prefix(2)), clearedAt: [lateUTC],
                                                calendar: .nekoGregorian(in: japanese))),
                "two app days and a cleared day: may ask")
        require(ReviewPromptPolicy.usedDays(three, clearedAt: []) == three, "no clears change nothing")

        print("PASS usage report: names, buckets, local days, 7-day window, batches, payload fields, review prompt")
    }
}

private enum UsagePayloadCheck {
    static func payload(_ record: UsageDayRecord, state: UsageState) -> UsageReportPayload {
        UsageReportPayload(record: record, fallbackState: state, app: "1.0 (343)", os: "18")
    }
}
