import CoreGraphics
import Foundation

// What the tools print, built from synthetic cats (11/8). Each check names a
// mistake that once reached a TestFlight build, so it stops CI instead.
@main
struct ToolOutputVerifier {
    struct Failure: Error, CustomStringConvertible { let description: String }
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    static func stamp<Value: Codable & Equatable & Sendable>(_ value: Value) -> CatCareStamped<Value> {
        .init(value: value, editedAt: t0, editedBy: "verify")
    }
    static func check(_ ok: Bool, _ message: String) throws {
        if !ok { throw Failure(description: message) }
    }
    static func has(_ rows: [(String, String)], _ label: String, _ value: String) -> Bool {
        rows.contains { $0.0 == label && $0.1 == value }
    }

    static func main() throws {
        try neuteredWords()
        try mealsRow()
        try evacuationSheetLeavesOutUnwritten()
        try careMemoRequestIsWrittenInOnePlace()
        try careMemoRows()
        try careMemoVetPrefersTheCatsOwn()
        try careMemoOffersEveryProfile()
        try careMemoHouseNotes()
        try careMemoCheckTable()
        try careMemoPlainText()
        try lostCatOldDraftDecodes()
        try lostCatContactedOffices()
        try lostCatDaysKeepTheirDay()
        try lostCatFoundPost()
        try lostCatEndingKeepsTheCat()
        try lostCatSearchingNeedsAFlyerOrAnOffice()
        try lostCatOutputSizes()
        try identifyingPhotosMoveToCatCare()
        print("Tool outputs: care memo, evacuation sheet, lost-cat outputs and shared lines checked")
    }

    /// 11/9: 見分ける写真 are chosen in 「この子のこと」 only. Each tool's older
    /// photo stays in its record (saved and read back as before, no version
    /// raised) and is taken in once, 迷子 → 避難 → 預ける.
    static func identifyingPhotosMoveToCatCare() throws {
        let profile = UUID(), toolID = UUID()
        var lost = LostCatDraft(); lost.faceFileName = "lost-face.jpg"; lost.bodyFileName = "lost-body.jpg"
        var evacuation = EvacuationCat(); evacuation.profileID = profile.uuidString; evacuation.toolCatID = toolID
        evacuation.photos = ["reference": "evac-usual.jpg", "body": "evac-body.jpg", "withOwner": "evac-owner.jpg"]
        var care = CareCat(); care.profileID = profile.uuidString; care.toolCatID = toolID; care.photoName = "care.jpg"
        var evacuationPlan = EvacuationPlan(); evacuationPlan.cats = [evacuation]
        var carePlan = CareHandoffPlan(); carePlan.cats = [care]

        // The older fields are still saved and read back: nothing is dropped.
        let lostAgain = try JSONDecoder().decode(LostCatDraft.self, from: JSONEncoder().encode(lost))
        try check(lostAgain.faceFileName == "lost-face.jpg" && lostAgain.bodyFileName == "lost-body.jpg",
                  "迷子's older photos stay in the draft")
        let evacuationAgain = try JSONDecoder().decode(EvacuationPlan.self, from: JSONEncoder().encode(evacuationPlan))
        try check(evacuationAgain.cats[0].photos == evacuation.photos, "避難's older photos stay, the owner photo too")
        let careAgain = try JSONDecoder().decode(CareHandoffPlan.self, from: JSONEncoder().encode(carePlan))
        try check(careAgain.cats[0].photoName == "care.jpg", "預ける's older photo stays")
        try check(LostCatDraft.schemaVersion == 1 && evacuationAgain.schemaVersion == 1 && careAgain.schemaVersion == 1,
                  "no saved version was raised, so older versions still read them")

        // What each tool kept: 避難's usual photo stands in for a face; the owner photo never counts.
        try check(evacuation.legacyIdentifyingPhoto(.face) == "evac-usual.jpg"
                  && evacuation.legacyIdentifyingPhoto(.body) == "evac-body.jpg", "避難's face and body")
        var withFace = evacuation; withFace.photos["face"] = "evac-face.jpg"
        try check(withFace.legacyIdentifyingPhoto(.face) == "evac-face.jpg", "a face photo comes before the usual one")
        let sources = CatCareToolPhotos.all(lost: [profile.uuidString: lost, "guest-legacy": lost],
                                            evacuation: evacuationPlan, care: carePlan)
        try check(sources.map(\.tool) == ["LostCat", "Evacuation", "CareHandoff"],
                  "an unregistered cat's draft has no 「この子のこと」 to go to")
        try check(!sources.contains { $0.face == "evac-owner.jpg" || $0.body == "evac-owner.jpg" },
                  "the photo with the owner is never taken in")
        try check(sources[2].face == "care.jpg" && sources[2].body == nil, "預ける's photo was the face")
        try check(LostCatCatCareKey.parse(profile.uuidString)?.profileID == profile
                  && CatCareToolPhotos.lostCat(key: "guest-tool-\(toolID.uuidString)", draft: lost)?.catID == toolID
                  && LostCatCatCareKey.parse("guest-legacy") == nil && LostCatCatCareKey.parse("guest-fixture-1") == nil,
                  "迷子's keys: a profile, a tool cat, or no 「この子のこと」")

        // 迷子 first, whatever order the tools are read in; one record for the cat.
        var state = CatCareState(deviceID: "phone", now: t0)
        let plan = CatCareIdentifyingPhotos.adoptions(Array(sources.reversed()), state: state)
        try check(plan.map(\.file) == ["lost-face.jpg", "lost-body.jpg"], "迷子's photos are taken first")
        for adoption in plan {
            CatCareIdentifyingPhotos.apply(adoption, ref: .init(fileName: adoption.file), to: &state, now: t0)
        }
        try check(state.cats.count == 1 && state.cats[0].profileID == profile
                  && state.cats[0].facePhoto?.editedBy == "import:LostCat", "one record holds both")
        try check(CatCareIdentifyingPhotos.adoptions(sources, state: state).isEmpty, "taken in once")

        // Without 迷子: 避難, then 預ける.
        let fresh = CatCareState(deviceID: "phone", now: t0)
        let noLost = CatCareToolPhotos.all(lost: [:], evacuation: evacuationPlan, care: carePlan)
        try check(CatCareIdentifyingPhotos.adoptions(noLost, state: fresh).map(\.file) == ["evac-usual.jpg", "evac-body.jpg"],
                  "避難 before 預ける")
        var bare = evacuationPlan; bare.cats[0].photos = ["withOwner": "evac-owner.jpg"]
        let careOnly = CatCareToolPhotos.all(lost: [:], evacuation: bare, care: carePlan)
        try check(CatCareIdentifyingPhotos.adoptions(careOnly, state: fresh).map(\.file) == ["care.jpg"],
                  "預ける's photo when no other tool has one")
    }

    /// 347: 「去勢・避妊 済み」 read oddly for a male cat.
    static func neuteredWords() throws {
        try check(CatCareFormat.neutered(.yes, sex: .male) == "去勢済み", "a neutered male reads 去勢済み")
        try check(CatCareFormat.neutered(.yes, sex: .female) == "避妊済み", "a spayed female reads 避妊済み")
        try check(CatCareFormat.neutered(.yes, sex: .unknown) == "去勢・避妊済み", "unknown sex keeps both words")
        try check(CatCareFormat.neutered(.no, sex: .male) == "去勢はまだ", "not yet reads as not yet")
        try check(CatCareFormat.neutered(.unknown, sex: .male) == nil, "unknown is left out")
        var record = CatCareRecord(catID: UUID())
        for value in ["Unknown", "Unknown trigger", "未確認", "未記入"] {
            record.conditions = stamp(value)
            let vet = CatCareSummary.veterinaryFields(record, household: nil)
            try check(has(vet, "持病", value), "written conditions survive placeholder collisions")
            try check(has(vet, "アレルギー", ""), "unconfirmed allergy stays separate")
        }
        record.conditions = nil
        record.sex = stamp(.male); record.neutered = stamp(.yes)
        let rows = CatCareSummary.evacuationFields(record, today: nil)
        try check(has(rows, "性別・年齢・体重", "オス・去勢済み"), "the evacuation sheet uses the plain words")
    }

    /// 11/11: the ごはん row read 「3回」/「0回」, as if counting feedings.
    static func mealsRow() throws {
        func meal(_ time: String, _ food: String = "", _ amount: String = "", _ order: Int = 0) -> CatCareMeal {
            CatCareMeal(time: time, food: food, amount: amount, order: order, editedAt: t0, editedBy: "verify")
        }
        try check(CatCareFormat.meals([]) == "未記入", "no meals reads 未記入, not 0回")
        try check(CatCareFormat.meals([meal(" 朝7時 "), meal("夜7時")]) == "朝7時・夜7時", "meal times joined with ・")
        try check(CatCareFormat.meals([meal("", "腎臓ケア"), meal("", "", "20g")]) == "腎臓ケア・20g",
                  "no time falls back to food, then amount")
        try check(CatCareFormat.meals([meal("朝7時"), meal("昼"), meal("夜7時"), meal("寝る前")]) == "朝7時・昼・夜7時 ほか",
                  "more than 3 keeps the first 3 and adds ほか")
    }

    /// 347: the evacuation show screen printed 「未記入」 rows.
    static func evacuationSheetLeavesOutUnwritten() throws {
        var record = CatCareRecord(catID: UUID())
        record.sex = stamp(.female)
        var disclosure = EvacuationDisclosure()
        disclosure.food = true; disclosure.handling = true; disclosure.medical = true; disclosure.contact = true
        let all = CatCareSummary.evacuationShareFields(record, legacy: EvacuationCat(), household: nil,
                                                       planContact: "", disclosure: disclosure)
        try check(all.contains { $0.1.isEmpty }, "the fixture has unwritten rows to leave out")
        let shown = CatCareSummary.shown(all)
        try check(!shown.contains { $0.1.isEmpty }, "no 未記入 or 未確認 is shown")
        try check(shown.contains { $0.0 == "性別・年齢・体重" && $0.1.hasPrefix("メス") }, "what is written stays")
    }

    /// 347: for a cat shared in the family notebook, the period typed where the
    /// memo is made was not printed. One place to write; the household request
    /// of this iPhone never prints with a shared cat.
    static func careMemoRequestIsWrittenInOnePlace() throws {
        var own = CareCat(); own.name = "あめ"
        var shared = CareCat(); shared.name = "むぎ"; shared.familyContext = CareHandoffContext()
        var plan = CareHandoffPlan(); plan.cats = [own, shared]
        plan.recipient = "PRIVATE HOUSEHOLD RECIPIENT"

        var family = CareHandoffDisclosure(); family.catIDs = [shared.id]
        plan.setRequestText("11月10日まで", \.period, \.period, chosen: family.catIDs)
        try check(plan.requestText(\.period, \.period, chosen: family.catIDs) == "11月10日まで", "the form reads back what was typed")
        try check(has(family.requestFields(cat: plan.cats[1], plan: plan), "お願いする期間", "11月10日まで"),
                  "what was typed is printed with the shared cat")
        try check(plan.period.isEmpty, "the household request is left as it was")
        try check(!family.commonFields(plan: plan).contains { $0.1.contains("PRIVATE") },
                  "the household request never prints with a shared cat")

        var household = CareHandoffDisclosure(); household.catIDs = [own.id]
        plan.setRequestText("土曜の朝まで", \.period, \.period, chosen: household.catIDs)
        try check(has(household.commonFields(plan: plan), "お願いする期間", "土曜の朝まで"),
                  "without a shared cat the memo's own request is printed")
        try check(household.requestFields(cat: plan.cats[0], plan: plan).isEmpty, "no per-cat request without a shared cat")
        try check(plan.cats[1].familyContext?.period == "11月10日まで", "the shared cat keeps its own request")
        var other = CareCat()
        other.familyContext = CareHandoffContext(period: "11/21–22")
        plan.cats.append(other)
        let all = Set(plan.cats.map(\.id))
        try check(plan.requestGroups(chosen: all).count == 3, "independent recipients and periods")
        plan.setRequestText("mixed", \.period, \.period, chosen: all)
        plan.setRequestText("11/24–25", \.period, \.period, chosen: [other.id])
        try check(plan.period == "土曜の朝まで" && plan.cats[1].familyContext?.period == "11月10日まで"
                  && plan.cats[2].familyContext?.period == "11/24–25", "editing one stays within its group")
    }

    /// 11/8: the handed memo leaves out what is not written and always says
    /// an indoor cat must not go out.
    static func careMemoRows() throws {
        var record = CatCareRecord(catID: UUID())
        record.indoorOnly = stamp(.yes)
        record.litter = stamp("毎朝きれいに")
        var cat = CareCat(); cat.name = "むぎ"; cat.important = "玄関に注意"
        let everyday = CatCareSummary.careHandoffLines(record, legacy: cat)
        try check(has(everyday, "暮らし", "外に出さない（室内飼い）"), "an indoor cat is said to stay in")
        var disclosure = CareHandoffDisclosure(); disclosure.catIDs = [cat.id]
        let rows = disclosure.fields(cat: cat, everyday: everyday + [("水", "")], health: [], vet: [])
        try check(rows.first.map { $0.0 == "まず伝えたいこと" } == true, "this time's note comes first")
        try check(!rows.contains { CareHandoffDisclosure.isUnwritten($0.1) }, "no unwritten row is printed")
        try check(!rows.contains { $0.0 == "水" }, "an empty row is left out")
    }

    /// 11/8: the care memo used the household vet even when the cat has its own.
    static func careMemoVetPrefersTheCatsOwn() throws {
        var record = CatCareRecord(catID: UUID())
        record.vetOverride = stamp(Optional(CatCareVet(name: "むぎ専門の病院", phone: "03-0000-0001", note: "")))
        var household = CatCareHousehold()
        household.vet = stamp(CatCareVet(name: "家の病院", phone: "03-0000-0002", note: ""))
        let rows = CareHandoffDisclosure.vetFields(plan: CareHandoffPlan(), household: household, record: record)
        try check(rows.contains { $0.1.contains("むぎ専門の病院") }, "the cat's own vet is printed")
        try check(!rows.contains { $0.1.contains("家の病院") }, "the household vet is not printed over it")
    }

    /// Round 2 (11/8), 347: あめ had a profile but no care memo, so it could not
    /// be chosen in 「お願いする猫」.
    static func careMemoOffersEveryProfile() throws {
        var mugi = CareCat(); mugi.profileID = "PROFILE-MUGI"
        var plan = CareHandoffPlan(); plan.cats = [mugi]
        try check(plan.profileIDsWithoutMemo(["PROFILE-MUGI", "PROFILE-AME", "PROFILE-AME", "PROFILE-SORA"])
                  == ["PROFILE-AME", "PROFILE-SORA"], "every profile without a memo is offered once, in order")
        try check(plan.profileIDsWithoutMemo([]).isEmpty, "no profile, nothing offered")
    }

    /// Round 2 (11/8): 「家の中のこと」 is printed once, only what is written,
    /// and an older saved plan without it still opens.
    static func careMemoHouseNotes() throws {
        let old = #"{"schemaVersion":1,"cats":[],"recipient":"","period":"","request":"","contact":"","backupContact":"","veterinarian":""}"#
        let decoded = try JSONDecoder().decode(CareHandoffPlan.self, from: Data(old.utf8))
        try check(decoded.houseFoodPlace == nil && decoded.houseOther == nil, "an older plan opens without the house notes")

        var mugi = CareCat(); mugi.name = "むぎ"; mugi.updatedAt = t0
        var ame = CareCat(); ame.name = "あめ"; ame.updatedAt = t0
        var plan = CareHandoffPlan(); plan.cats = [mugi, ame]
        plan.houseFoodPlace = "洗面所の棚の下"; plan.houseCarrierPlace = "  "; plan.houseHidingPlace = "ベッドの下"
        let again = try JSONDecoder().decode(CareHandoffPlan.self, from: JSONEncoder().encode(plan))
        try check(again == plan, "the house notes are saved")

        var disclosure = CareHandoffDisclosure(); disclosure.catIDs = [mugi.id, ame.id]
        let common = disclosure.commonFields(plan: plan, household: nil)
        try check(has(common, "フードと砂の置き場所", "洗面所の棚の下") && has(common, "隠れる場所", "ベッドの下"),
                  "the house notes are on page 1")
        try check(!common.contains { $0.0 == "キャリーの場所" || $0.0 == "家の中のこと" }, "an empty house row is left out")
        try check(common.filter { $0.0 == "フードと砂の置き場所" }.count == 1, "once for every cat")
        try check(!disclosure.fields(cat: mugi).contains { $0.0 == "フードと砂の置き場所" }, "never with one cat")
        try check(CareHandoffDisclosure.houseFields(plan: CareHandoffPlan()).isEmpty, "nothing written, nothing printed")
    }

    /// Round 2 (11/8): 「日ごとのチェック表」. One row a day for a date range,
    /// else 7 blank rows; 「薬」 only when a chosen cat takes medicine.
    static func careMemoCheckTable() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 8, hour: 9))!
        func days(_ period: String) -> [String]? { CareCheckTable.days(period: period, now: now, calendar: calendar) }

        try check(days("11月10日 夜〜11月12日 朝") == ["11/10（火）", "11/11（水）", "11/12（木）"],
                  "the example on the make page is a range of three days")
        try check(days("12/30〜1/2") == ["12/30（水）", "12/31（木）", "1/1（金）", "1/2（土）"], "a range over New Year")
        try check(days("November 3 in the evening to November 5 in the morning") == days("11/3〜11/5"), "US dates with month names")
        try check(days("11/3/2026 to 11/5/2026") == days("2026/11/3〜2026/11/5"), "US dates with explicit years")
        try check(days("１１／３〜５日") == ["11/3（火）", "11/4（水）", "11/5（木）"], "full-width digits and an end without its month")
        try check(days("1月3日〜1月5日") == ["1/3（日）", "1/4（月）", "1/5（火）"], "a date half a year back is next year's")
        try check(days("2027年2月27日〜3月1日") == ["2/27（土）", "2/28（日）", "3/1（月）"], "a year written is used")
        try check(days("11/8〜11/8") == ["11/8（日）"], "one day")
        // 11/21: nights and days, and 「1.5」 is not January 5.
        try check(days("11/3から2泊3日") == ["11/3（火）", "11/4（水）", "11/5（木）"], "2泊3日 is three days")
        try check(days("11月3日から2泊") == ["11/3（火）", "11/4（水）", "11/5（木）"], "2泊 ends the day after the second night")
        try check(days("11月3日から3日間") == ["11/3（火）", "11/4（水）", "11/5（木）"], "3日間 counts the first day")
        try check(days("11/3〜5日（2泊3日）") == ["11/3（火）", "11/4（水）", "11/5（木）"], "an end day said with the nights")
        try check(days("11.3〜11.5") == ["11/3（火）", "11/4（水）", "11/5（木）"], "dates with a dot")
        try check(days("12/30から1.5日") == nil, "1.5日 is not January 5")
        try check(days("約1.5週間 11/3〜11/5") == ["11/3（火）", "11/4（水）", "11/5（木）"], "a number before the dates is not one")
        try check(days("11/3〜11/5 ごはん1.5杯") == ["11/3（火）", "11/4（水）", "11/5（木）"], "a number after the dates is not one")
        for period in ["11月10日まで", "", "土曜の朝から月曜の夜", "11/1〜12/31", "2/30〜3/2", "1.5", "11/3から0泊"] {
            try check(days(period) == nil, "not a range: \(period)")
        }
        for short in ["Jan 15–17", "January 15–17, 2027", "January 15 for 2 nights", "Jan 15 for 3 days",
                      "Jan 15 to 17", "1/15-17", "1月15日〜17日"] {
            try check(days(short) == days("2027/1/15〜2027/1/17"), "same three days: " + short)
        }
        try check(days("Jan 15 to 5:30") == nil && days("Jan 15 for 0 nights") == nil, "ambiguous end")
        try careMemoOldStayExpires(calendar: calendar)
        let blank = CareCheckTable(stays: [("むぎ", "11月10日まで"), ("あめ", "11/10〜11/12")],
                                   medicine: false, now: now, calendar: calendar)
        try check(blank.rowsByCat[0] == Array(repeating: "", count: 7), "7 blank rows when the period is not a range")
        try check(blank.rowsByCat[1] == days("11/10〜11/12"), "the other cat has its own dates")
        try check(blank.catNames == ["むぎ", "あめ"], "one block a cat")
        try check(blank.columns == ["ごはん", "トイレ", "様子"], "no 薬 column without medicine")
        try check(CareCheckTable.columns(medicine: true) == ["ごはん", "薬", "トイレ", "様子"], "the 薬 column with medicine")

        var record = CatCareRecord(catID: UUID())
        try check(!CareCheckTable.hasMedicine(record) && !CareCheckTable.hasMedicine(nil), "no medicine written")
        record.medications = [CatCareMedication(name: "  ", editedAt: t0, editedBy: "verify")]
        try check(!CareCheckTable.hasMedicine(record), "an empty medicine is not one")
        record.medications.append(CatCareMedication(name: "腎臓の薬", editedAt: t0, editedBy: "verify"))
        try check(CareCheckTable.hasMedicine(record), "a written medicine")
        record.medications[1].deletedAt = t0
        try check(!CareCheckTable.hasMedicine(record), "a deleted medicine is not one")
    }

    /// 11/21: 14 days after a memo, only the period and the request it handed
    /// over are emptied; text typed since, a stay still ahead, and a plan
    /// saved before (nothing recorded) are kept.
    static func careMemoOldStayExpires(calendar: Calendar) throws {
        let made = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 9))!
        let later = made.addingTimeInterval(20 * 24 * 60 * 60)
        var plan = CareHandoffPlan()
        plan.period = "11/3〜11/5"; plan.request = "写真を送ってください"
        plan.lastMadeAt = made; plan.madePeriod = plan.period; plan.madeRequest = plan.request
        try check(!plan.requestIsStale(now: made.addingTimeInterval(13 * 24 * 60 * 60), calendar: calendar), "not before 14 days")
        var handed = plan
        try check(handed.clearStaleRequest(now: later, calendar: calendar), "an old trip expires")
        try check(handed.period.isEmpty && handed.request.isEmpty && handed.lastMadeAt == nil, "the handed text is emptied")
        var typed = plan
        typed.period = "12/20から2泊"; typed.request = "夜は窓を閉めてください"
        _ = typed.clearStaleRequest(now: later, calendar: calendar)
        try check(typed.period == "12/20から2泊" && typed.request == "夜は窓を閉めてください", "the next stay typed since stays")
        var half = plan
        half.request = "夜は窓を閉めてください"
        _ = half.clearStaleRequest(now: later, calendar: calendar)
        try check(half.period.isEmpty && half.request == "夜は窓を閉めてください", "only the unchanged text expires")
        var ahead = plan
        ahead.period = "12/1〜12/3"; ahead.madePeriod = ahead.period
        try check(!ahead.requestIsStale(now: later, calendar: calendar), "a stay still ahead is not old")
        try check(!ahead.clearStaleRequest(now: later, calendar: calendar) && ahead.period == "12/1〜12/3", "and stays")
        try check(!plan.requestIsStale(now: made.addingTimeInterval(14 * 86400), calendar: calendar), "exactly 14 days")
        for period in ["Jan 15–17", "1/15–17", "January 15 to February 20", "1月15日〜2月20日", "未定", ""] {
            var pending = plan
            pending.period = period; pending.madePeriod = period
            try check(!pending.clearStaleRequest(now: later, calendar: calendar) && pending.request == plan.request,
                      "future, long, or unclear requests stay: " + period)
        }
        var older = plan
        older.madePeriod = nil; older.madeRequest = nil
        _ = older.clearStaleRequest(now: later, calendar: calendar)
        try check(older.period == "11/3〜11/5" && older.request == "写真を送ってください", "a plan saved before keeps its text")
        let json = try JSONEncoder().encode(plan)
        try check(try JSONDecoder().decode(CareHandoffPlan.self, from: json) == plan, "the new fields round-trip")
        var object = try JSONSerialization.jsonObject(with: json) as! [String: Any]
        object.removeValue(forKey: "madePeriod"); object.removeValue(forKey: "madeRequest")
        let back = try JSONDecoder().decode(CareHandoffPlan.self, from: JSONSerialization.data(withJSONObject: object))
        try check(back.madePeriod == nil && back.period == plan.period, "a plan without them still opens")
    }

    /// Round 2 (11/8): 「文字で送る」. The same rows as the PDF, as text to paste.
    static func careMemoPlainText() throws {
        let text = CareHandoffDisclosure.plainText(heading: "お世話メモ",
            common: [("お願いする期間", "11月10日〜11月12日"), ("キャリーの場所", "玄関の物入れ"), ("水", "")],
            cats: [(name: "むぎ", fields: [("まず伝えたいこと", "玄関に注意"), ("ごはん 1", "時間：8時\nフード：カリカリ"),
                                         ("トイレ", "")]),
                   (name: "あめ", fields: [("接し方・苦手なこと", "大きな音が苦手")])],
            notes: CareHandoffDisclosure.closingNotes(health: false, contacts: true))
        try check(text.hasPrefix("お世話メモ\n\nお願いする期間：11月10日〜11月12日\nキャリーの場所：玄関の物入れ\n\n【むぎ】"),
                  "heading, the common rows once, then each cat")
        try check(text.contains("【むぎ】\nまず伝えたいこと：玄関に注意\nごはん 1：\n時間：8時\nフード：カリカリ"),
                  "a cat's rows under its name; a long value on its own lines")
        try check(text.contains("【あめ】\n接し方・苦手なこと：大きな音が苦手"), "every chosen cat")
        try check(text.range(of: "【むぎ】")!.lowerBound < text.range(of: "【あめ】")!.lowerBound, "in the memo's order")
        try check(!text.contains("未記入") && !text.contains("水："), "no unwritten row")
        try check(text.hasSuffix("薬・持病・アレルギーは載せていません。飼い主に聞いてください。"), "what was left out is said")
        try check(!text.contains("連絡先は、このメモには載せていません。"), "contacts were shown")
    }

    // MARK: 迷子のとき, round 2 (11/8)

    /// A draft saved before round 2 has no `incident`: it still opens, and a
    /// log saved by a later version with an office this one does not know is kept.
    static func lostCatOldDraftDecodes() throws {
        let old = Data(#"{"schemaVersion":1,"name":"むぎ","features":"茶白","collar":"","approachAdvice":"","contact":"090","lastSeenNear":"公園","updatedAt":0}"#.utf8)
        let draft = try JSONDecoder().decode(LostCatDraft.self, from: old)
        try check(draft.incident == nil && draft.name == "むぎ" && draft.lastSeenNear == "公園", "an old draft decodes")
        try check(draft.schemaVersion == LostCatDraft.schemaVersion, "the schema version stays, so backups still accept it")
        try check(draft.hasIncident, "a place is an incident")
        try check(!LostCatDraft().hasIncident, "an empty draft offers no 「見つかりました」")
        let later = Data(#"{"contactedOffices":[{"office":"futureOffice","contactedAt":0}],"futureField":true}"#.utf8)
        var log = try JSONDecoder().decode(LostCatIncidentLog.self, from: later)
        try check(log.contactedCount == 0, "an unknown office is not counted")
        log.setContacted(.police, on: t0, now: t0)
        try check(log.contactedOffices?.contains { $0.office == "futureOffice" } == true, "an unknown office is kept")
        let empty = try JSONDecoder().decode(LostCatIncidentLog.self, from: Data("{}".utf8))
        try check(empty.isEmpty, "every log field is optional")
    }

    /// 11/21: a day marked in another time zone shows the same day here;
    /// an older draft without the day keeps its saved instant.
    static func lostCatDaysKeepTheirDay() throws {
        let calendar = LostCatText.calendar
        let noon = calendar.date(from: DateComponents(year: 2026, month: 11, day: 8, hour: 12))!
        var log = LostCatIncidentLog()
        log.contactedOffices = [LostCatContactedOffice(office: "police", contactedAt: noon, contactedOn: "2026-11-09")]
        log.savedNextCheckAt = noon; log.nextCheckOn = "2026-11-10"
        try check(LostCatText.day(log.contactedAt(.police)!) == "11月9日"
                  && LostCatText.day(log.nextCheckAt!) == "11月10日", "a saved day stays that day")
        log.contactedOffices = [LostCatContactedOffice(office: "police", contactedAt: noon)]
        log.nextCheckOn = nil
        try check(log.contactedAt(.police) == noon && log.nextCheckAt == noon, "older drafts keep the instant")
        log.nextCheckAt = noon
        try check(log.nextCheckOn == "2026-11-08" && log.savedNextCheckAt == noon, "setting writes the day")
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(log)) as? [String: Any]
        try check(json?["nextCheckAt"] != nil && json?["savedNextCheckAt"] == nil && json?["nextCheckOn"] as? String == "2026-11-08",
                  "the saved key is unchanged")
        let old = try JSONDecoder().decode(LostCatIncidentLog.self, from: Data(#"{"nextCheckAt":10}"#.utf8))
        try check(old.nextCheckAt == Date(timeIntervalSinceReferenceDate: 10) && old.nextCheckOn == nil, "an older log reads")
    }

    /// 「連絡済み 3/4・次に確かめる日 11月9日」 on the guide row.
    static func lostCatContactedOffices() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 8, hour: 21))!
        try check(LostCatOffice.allCases.map(\.title) == ["動物愛護センター", "保健所", "警察", "近くの動物病院"],
                  "the offices step 2 of the guide names, in its order")
        var draft = LostCatDraft()
        try check(draft.incident == nil && draft.incidentLog.stateLine(now: now, calendar: calendar) == nil,
                  "nothing recorded: no line")
        var log = draft.incidentLog
        log.searchRegion = "US"
        try check(log.offices == [.animalCenter, .nearbyVet], "local contacts only")
        log.searchRegion = "JP"
        log.setContacted(.police, on: now, now: now, calendar: calendar)
        try check(log.nextCheckAt == calendar.date(from: DateComponents(year: 2026, month: 11, day: 9)),
                  "the first office sets the next day to check to tomorrow")
        try check(log.stateLine(now: now, calendar: calendar) == "連絡済み 1/4・次に確かめる日 11月9日", "one office and tomorrow")
        log.nextCheckAt = calendar.date(from: DateComponents(year: 2026, month: 11, day: 11))
        log.setContacted(.healthCenter, on: now, now: now, calendar: calendar)
        try check(LostCatText.day(log.nextCheckAt!, calendar: calendar) == "11月11日", "a chosen day is kept")
        log.setContacted(.animalCenter, on: calendar.date(byAdding: .day, value: -1, to: now)!, now: now, calendar: calendar)
        try check(log.stateLine(now: now, calendar: calendar) == "連絡済み 3/4・次に確かめる日 11月11日", "the guide row line")
        log.setContacted(.police, on: nil, now: now, calendar: calendar)
        try check(log.contactedAt(.police) == nil && log.contactedCount == 2, "a second tap unmarks")
        log.setContacted(.healthCenter, on: calendar.date(byAdding: .day, value: -2, to: now)!, now: now, calendar: calendar)
        try check(log.contactedCount == 2 && log.contactedOffices?.count == 2
                  && LostCatText.day(log.contactedAt(.healthCenter)!, calendar: calendar) == "11月6日",
                  "the day can be changed without a second entry")
        log.nextCheckAt = now
        try check(log.stateLine(now: now, calendar: calendar) == "連絡済み 2/4・次に確かめる日 今日", "today reads 今日")
        log.nextCheckAt = nil
        try check(log.stateLine(now: now, calendar: calendar) == "連絡済み 2/4", "the next day is optional")
        log.searchRegion = "US"
        try check(log.offices.contains(.healthCenter), "a previous contact stays visible")
        log.searchRegion = "JP"
        draft.incidentLog = log
        try check(draft.incident == log, "a log is saved with the draft")
        let encoded = try JSONEncoder().encode(draft)
        try check(try JSONDecoder().decode(LostCatDraft.self, from: encoded).incident == log, "the log reads back")
        draft.incidentLog = LostCatIncidentLog()
        try check(draft.incident == nil, "an emptied log is saved as nothing")
    }

    /// The post that closes the earlier ones: the same hashtags, no empty line.
    static func lostCatFoundPost() throws {
        try check(LostCatText.foundPost(name: "むぎ", message: "  近所の方が知らせてくださいました。 ")
                  == "見つかりました。\nむぎ\nご協力ありがとうございました。\n近所の方が知らせてくださいました。\n#迷子猫 #迷い猫",
                  "title, name, thanks, message and the hashtags")
        try check(LostCatText.foundPost(name: "", message: "  ")
                  == "見つかりました。\nご協力ありがとうございました。\n#迷子猫 #迷い猫", "nothing unwritten is printed")
        try check(LostCatText.hashtags == "#迷子猫 #迷い猫", "the flyer's hashtags")
        try check(LostCatText.takeDownFlyers == "貼ったチラシをはがしに行きましょう", "the reminder after sharing")
        var draft = LostCatDraft()
        draft.foundMessage = "ありがとうございました"
        try check(draft.incident?.foundMessage == "ありがとうございました", "the message is kept with the draft")
        draft.foundMessage = ""
        try check(draft.incident == nil, "an emptied message leaves nothing")
    }

    /// 「この迷子の記録を終える」 clears the incident and keeps the cat.
    /// 11/13: 「○○を探しています」 only once a flyer was made or an office
    /// contacted, until 「見つかりました」 is written or the record is ended.
    static func lostCatSearchingNeedsAFlyerOrAnOffice() throws {
        var draft = LostCatDraft()
        draft.lastSeenNear = "公園"; draft.lastSeenAt = t0
        try check(draft.hasIncident && !draft.isSearching, "a place typed in to try the flyer is not a search")
        draft.flyerMadeAt = t0
        try check(draft.isSearching, "a made flyer is a search")
        draft.foundMessage = "見つかりました"
        try check(!draft.isSearching, "a written 「見つかりました」 ends the search")
        var office = LostCatDraft()
        office.incidentLog.setContacted(.police, on: t0, now: t0)
        try check(office.isSearching, "a contacted office is a search")
        draft.foundMessage = ""
        try check(!draft.endingIncident().isSearching && draft.endingIncident().flyerMadeAt == nil, "ending clears it")
        let old = Data(#"{"schemaVersion":1,"name":"むぎ","features":"","collar":"","approachAdvice":"","contact":"","lastSeenNear":"公園","updatedAt":0}"#.utf8)
        let decoded = try JSONDecoder().decode(LostCatDraft.self, from: old)
        try check(decoded.flyerMadeAt == nil && !decoded.isSearching, "an old draft decodes, not searching")
    }

    static func lostCatEndingKeepsTheCat() throws {
        var draft = LostCatDraft()
        draft.faceFileName = "face.jpg"; draft.bodyFileName = "body.jpg"
        draft.name = "むぎ"; draft.features = "茶白"; draft.collar = "赤い首輪"
        draft.approachAdvice = "追いかけないでください"; draft.contact = "090"
        draft.prefilledFields = ["features"]
        draft.lastSeenNear = "公園"; draft.lastSeenAt = t0
        var log = LostCatIncidentLog()
        log.setContacted(.police, on: t0, now: t0)
        log.foundMessage = "ありがとう"
        draft.incident = log
        let ended = draft.endingIncident()
        try check(ended.lastSeenNear.isEmpty && ended.lastSeenAt == nil && ended.incident == nil, "the incident is cleared")
        try check(!ended.hasIncident, "「見つかりました」 is no longer offered")
        try check(ended.faceFileName == "face.jpg" && ended.bodyFileName == "body.jpg", "the photos stay")
        try check(ended.name == draft.name && ended.features == draft.features && ended.collar == draft.collar
                  && ended.approachAdvice == draft.approachAdvice && ended.contact == draft.contact
                  && ended.prefilledFields == draft.prefilledFields, "the cat's features and the contact stay")
    }

    /// The four outputs and the small flyer's 2 x 2 page.
    static func lostCatOutputSizes() throws {
        func ratio(_ size: CGSize) -> CGFloat { size.width / size.height }
        try check(LostCatOutput.allCases.map(\.title) == ["SNS・LINE", "ストーリー", NekoDisplayLocale.inUS ? "レターサイズのチラシ" : "A4判のチラシ", "小さいチラシ"], "the switch")
        try check(LostCatOutput.social.canvas == CGSize(width: 1080, height: 1350), "SNS stays 1080 x 1350 (4:5)")
        try check(LostCatOutput.story.canvas == CGSize(width: 1080, height: 1920), "the story is 1080 x 1920 (9:16)")
        try check(LostCatOutput.paper.canvas == LostCatOutput.smallPaper.canvas, "both flyers use the same page")
        try check(abs(ratio(LostCatOutput.paper.canvas) - (NekoDisplayLocale.inUS ? 8.5 / 11.0 : 210.0 / 297.0)) < 0.001, "regional paper size")
        let saved = UserDefaults.standard.string(forKey: LostCatOutput.paperKey)
        defer { UserDefaults.standard.set(saved, forKey: LostCatOutput.paperKey) }
        for (choice, size) in [("letter", CGSize(width: 612, height: 792)), ("a4", CGSize(width: 595.2, height: 841.8))] {
            UserDefaults.standard.set(choice, forKey: LostCatOutput.paperKey)
            try check(LostCatOutput.paper.canvas == size && LostCatOutput.smallPaper.canvas == size, "explicit paper size")
        }
        let insets = LostCatOutput.story.safeInsets
        try check(LostCatOutput.story.canvas.height - insets.top - insets.bottom >= LostCatOutput.social.canvas.height + 200,
                  "the story has more room for the photo than the SNS image")
        for output in [LostCatOutput.social, .paper, .smallPaper] {
            try check(output.safeInsets.top == 0 && output.safeInsets.bottom == 0, "only the story has insets")
        }
        try check(LostCatOutput.allCases.filter(\.sharesPost) == [.social], "the post goes with the SNS image only")
        try check(LostCatOutput.allCases.allSatisfy { $0.fileName.hasSuffix($0.isPDF ? ".pdf" : ".png") }, "file types")
        try check(LostCatOutput.exportFileNames.count == LostCatOutput.allCases.count + 1
                  && LostCatOutput.exportFileNames.contains(LostCatOutput.foundFileName), "every written file is cleaned up")
        try check(Set(LostCatOutput.allCases.map(\.accessibilityIdentifier)).count == 4
                  && LostCatOutput.social.accessibilityIdentifier == "lost-cat-share-image"
                  && LostCatOutput.paper.accessibilityIdentifier == "lost-cat-share-pdf", "the UI tests' buttons keep their names")
        let page = LostCatOutput.smallPaper.canvas
        let cells = LostCatSmallFlyer.cells(page: page)
        try check(cells.count == 4, "four copies")
        for (index, cell) in cells.enumerated() {
            try check(CGRect(origin: .zero, size: page).insetBy(dx: -0.001, dy: -0.001).contains(cell),
                      "copy \(index + 1) is on the page")
            try check(abs(ratio(cell.size) - ratio(page)) < 0.001, "copy \(index + 1) is A6, the shape of the page")
            for other in cells[(index + 1)...] {
                let overlap = cell.intersection(other)
                try check(overlap.isNull || overlap.width * overlap.height < 0.001, "copies do not overlap")
            }
        }
        let area = cells.reduce(0) { $0 + $1.width * $1.height }
        try check(abs(area - page.width * page.height) < 0.01, "the copies fill the page")
    }
}
