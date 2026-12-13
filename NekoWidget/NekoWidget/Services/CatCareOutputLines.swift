import Foundation

// What the tools show and print from 「この子のこと」, with no screen code, so
// CI can build it on a Mac and check the finished outputs (11/8: three output
// mistakes reached a TestFlight build). The store lookups live in CatCareView.

enum CatCareFormat {
    /// 「去勢済み」 for a male, 「避妊済み」 for a female, both words when the sex
    /// is not written; nil when it is not known (347: 「去勢・避妊 済み」 read oddly).
    static func neutered(_ value: CatCareTriState?, sex: CatCareSex?) -> String? {
        if ReportUnits.english {
            guard let value, value != .unknown else { return nil }
            switch sex ?? .unknown {
            case .male: return value == .yes ? "Neutered" : "Not neutered"
            case .female: return value == .yes ? "Spayed" : "Not spayed"
            case .unknown: return value == .yes ? "Spayed or neutered" : "Not spayed or neutered"
            }
        }
        let word: String = switch sex ?? .unknown {
        case .male: NSLocalizedString("去勢", comment: "")
        case .female: NSLocalizedString("避妊", comment: "")
        case .unknown: NSLocalizedString("去勢・避妊", comment: "")
        }
        switch value ?? .unknown {
        case .yes: return word + NSLocalizedString("済み", comment: "")
        case .no: return word + "はまだ"
        case .unknown: return nil
        }
    }
    static func day(_ day: CatCareDay) -> String {
        if ReportUnits.english {
            if Locale.current.region?.identifier == "US" { return String(format: "%02d/%02d/%04d", day.month, day.day, day.year) }
            return String(format: "%04d-%02d-%02d", day.year, day.month, day.day)
        }
        return "\(day.year)/\(day.month)/\(day.day)"
    }

    static func weight(_ grams: Int) -> String {
        if ReportUnits.weight == "lb" { return String(format: "%.2f lb", ReportUnits.weightValue(grams: grams, unit: "lb")) }
        return grams >= 1000 ? String(format: "%.2fkg", Double(grams) / 1000) : "\(grams)g"
    }

    /// The ごはん row: 「朝7時・夜7時」 in list order (an entry without a time
    /// uses its food, then its amount), at most 3 then 「 ほか」; 「未記入」 when
    /// none. 「3回」/「0回」 read as how many times the cat was fed.
    static func meals(_ meals: [CatCareMeal]) -> String {
        let labels = meals.compactMap { meal in
            [meal.time, meal.food, meal.amount]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
        }
        guard !labels.isEmpty else { return NSLocalizedString("未記入", comment: "") }
        let shown = labels.prefix(3).joined(separator: NSLocalizedString("・", comment: ""))
        return labels.count > 3 ? shown + NSLocalizedString(" ほか", comment: "") : shown
    }
}

// MARK: - What tools show from 「この子のこと」

/// Read-only lines a tool shows or exports. Empty items say so instead of
/// inventing anything; nothing here is a medical judgement.
enum CatCareSummary {
    /// What is shown or printed for others: rows that only say 「未記入」 or
    /// 「未確認」 are left out (347).
    static func shown(_ lines: [(String, String)]) -> [(String, String)] {
        lines.filter { ![NSLocalizedString("未記入", comment: ""), NSLocalizedString("未記入（飼い主に聞いてください）", comment: "")].contains($0.1) && ![NSLocalizedString("未確認", comment: "")].contains($0.1) }
    }

    /// For 「病院で見せる」: what a vet usually asks first.
    static func veterinaryFields(_ record: CatCareRecord?, household: CatCareHousehold?) -> [(String, String)] {
        // Only an empty value denotes a missing row. Literal user text is preserved.
        let empty = ""
        func text(_ value: String?) -> String {
            let trimmed = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? empty : trimmed
        }
        var fields: [(String, String)] = []
        let sex: String = switch record?.sex?.value ?? .unknown {
        case .male: NSLocalizedString("オス", comment: "")
        case .female: NSLocalizedString("メス", comment: "")
        case .unknown: NSLocalizedString("未記入", comment: "")
        }
        let neutered: String = CatCareFormat.neutered(record?.neutered?.value, sex: record?.sex?.value) ?? NSLocalizedString("去勢・避妊 未記入", comment: "")
        // Both unknown: one 「未記入」, not 「未記入・去勢・避妊 未記入」.
        let bothUnknown = (record?.sex?.value ?? .unknown) == .unknown && (record?.neutered?.value ?? .unknown) == .unknown
        fields.append((NSLocalizedString("性別", comment: ""), bothUnknown ? empty : sex + NSLocalizedString("・", comment: "") + neutered))
        fields.append((NSLocalizedString("年齢", comment: ""), CatCareLostCat.age(record?.birthday?.value, today: CatCareDay(date: Date())) ?? empty))
        fields.append((NSLocalizedString("マイクロチップ", comment: ""), record?.microchipStatus == CatCareMicrochipStatus.none
                       ? NSLocalizedString("入っていない", comment: "") : text(record?.microchip?.value)))
        fields.append((NSLocalizedString("持病", comment: ""), record?.conditionsStatus == CatCareConditionsStatus.none
                       ? NSLocalizedString("なし", comment: "") : text(record?.conditions?.value)))
        let allergy: String = switch record?.allergy?.value.status ?? .unknown {
        case .none: NSLocalizedString("なし", comment: "")
        case .recorded: text(record?.allergy?.value.text)
        case .unknown: empty
        }
        fields.append((NSLocalizedString("アレルギー", comment: ""), allergy))
        let medications = (record?.activeMedications ?? []).map { medication in
            [medication.name, medication.dose, medication.schedule].filter { !$0.isEmpty }.joined(separator: NSLocalizedString("・", comment: ""))
        }
        fields.append((NSLocalizedString("飲んでいる薬", comment: ""), medications.isEmpty ? empty : medications.joined(separator: "\n")))
        let vaccinations = (record?.activeVaccinations ?? []).prefix(3).map {
            "\($0.kind)（\(CatCareFormat.day($0.givenOn))）" + (record?.vaccinationProof($0.id) != nil ? NSLocalizedString(" 証明あり", comment: "") : "")
        }
        fields.append((NSLocalizedString("ワクチン", comment: ""), vaccinations.isEmpty
                       ? (record?.vaccinationStatus == CatCareVaccinationStatus.none ? NSLocalizedString("受けていない", comment: "") : empty)
                       : vaccinations.joined(separator: "\n")))
        fields.append((NSLocalizedString("体重の推移", comment: ""), weightTrend(record).map { $0.isEmpty ? empty : $0.joined(separator: "\n") } ?? empty))
        if let diet = record?.specialDiet?.value, !diet.isEmpty { fields.append((NSLocalizedString("療法食など", comment: ""), diet)) }
        let vet = record?.vetOverride?.value ?? household?.vet?.value
        if let vet, vet.vetStatus == CatCareVetStatus.none {
            fields.append((NSLocalizedString("かかりつけ病院", comment: ""), NSLocalizedString("まだない", comment: "")))
        } else if let vet, !vet.isEmpty {
            fields.append((NSLocalizedString("かかりつけ病院", comment: ""), [vet.name, vet.phone].filter { !$0.isEmpty }.joined(separator: " ")))
        }
        return fields
    }

    /// For 「預けるとき」: 「3歳・4.20kg（2026/10/20）」. Nil when neither is recorded.
    static func ageAndWeight(_ record: CatCareRecord?, today: CatCareDay? = CatCareDay(date: Date())) -> String? {
        var parts: [String] = []
        if let age = CatCareLostCat.age(record?.birthday?.value, today: today) { parts.append(age) }
        if let latest = record?.activeWeights.first {
            parts.append(CatCareFormat.weight(latest.grams) + "（\(CatCareFormat.day(latest.measuredOn))）")
        }
        return parts.isEmpty ? nil : parts.joined(separator: NSLocalizedString("・", comment: ""))
    }

    /// For 「預けるとき」 when health is shared: each medicine on its own line with
    /// dose and timing, and the allergy record. Only what the owner wrote.
    static func careHandoffHealthFields(_ record: CatCareRecord?) -> [(String, String)] {
        var fields: [(String, String)] = []
        let medicines = (record?.activeMedications ?? []).map { medicine in
            [medicine.name, medicine.dose, medicine.schedule, medicine.note]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }.joined(separator: NSLocalizedString("・", comment: ""))
        }.filter { !$0.isEmpty }
        if !medicines.isEmpty { fields.append((NSLocalizedString("飲んでいる薬（量・時間）", comment: ""), medicines.joined(separator: "\n"))) }
        switch record?.allergy?.value.status ?? .unknown {
        case .none: fields.append((NSLocalizedString("アレルギー", comment: ""), NSLocalizedString("なし", comment: "")))
        case .recorded:
            let text = (record?.allergy?.value.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            fields.append((NSLocalizedString("アレルギー", comment: ""), text.isEmpty ? NSLocalizedString("あり（くわしくは飼い主に聞いてください）", comment: "") : text))
        case .unknown: break
        }
        return fields
    }

    // MARK: One place for each fact

    private static func nonEmpty(_ value: String?) -> String? {
        let trimmed = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 「この子のこと」's value; the tool's older entry only for a field never
    /// set here. A field the owner cleared stays empty.
    private static func pick(_ field: CatCareStamped<String>?, _ legacy: String?, empty: String) -> String {
        if let field { return nonEmpty(field.value) ?? empty }
        return nonEmpty(legacy) ?? empty
    }

    /// 「朝7時 腎臓ケア 20g」, one meal a line.
    static func mealsText(_ record: CatCareRecord?) -> String? {
        let lines = (record?.activeMeals ?? []).map { meal in
            [meal.time, meal.food, meal.amount].compactMap(nonEmpty).joined(separator: " ")
        }.filter { !$0.isEmpty }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// 「キジトラ・しっぽが短い」.
    static func features(_ record: CatCareRecord?, legacy: String?) -> String? {
        if record?.coat != nil || record?.marks != nil {
            let parts = [record?.coat?.value, record?.marks?.value].compactMap(nonEmpty)
            return parts.isEmpty ? nil : parts.joined(separator: NSLocalizedString("・", comment: ""))
        }
        return nonEmpty(legacy)
    }

    /// For 「預けるとき」: everyday care, all from 「この子のこと」.
    /// 「未記入」 rows are shown in the app only; the handed memo leaves them out.
    static func careHandoffLines(_ record: CatCareRecord?, legacy cat: CareCat) -> [(String, String)] {
        let empty = NSLocalizedString("未記入（飼い主に聞いてください）", comment: "")
        var lines: [(String, String)] = []
        // 11/8: an indoor cat must not be let out; said right under the first notes.
        if record?.indoorOnly?.value == .yes { lines.append((NSLocalizedString("暮らし", comment: ""), NSLocalizedString("外に出さない（室内飼い）", comment: ""))) }
        if let about = ageAndWeight(record) { lines.append((NSLocalizedString("年齢・体重", comment: ""), about)) }
        let neverHadMeals = record?.meals.isEmpty ?? true
        let food = mealsText(record) ?? (neverHadMeals ? nonEmpty(cat.reusableFood) : nil)
        lines.append((NSLocalizedString("ごはん", comment: ""), food ?? empty))
        if let diet = nonEmpty(record?.specialDiet?.value) { lines.append((NSLocalizedString("療法食など", comment: ""), diet)) }
        lines.append((NSLocalizedString("水", comment: ""), pick(record?.water, cat.water, empty: empty)))
        lines.append((NSLocalizedString("トイレ", comment: ""), pick(record?.litter, cat.toilet, empty: empty)))
        lines.append((NSLocalizedString("接し方・苦手なこと", comment: ""), pick(record?.temperament, cat.handling, empty: empty)))
        return lines
    }

    /// For 「預けるとき」 when health is shared: medicines, allergy and conditions.
    /// A note written in the tool before is shown until 「この子のこと」 has them.
    static func careHandoffHealthLines(_ record: CatCareRecord?, legacy cat: CareCat) -> [(String, String)] {
        var fields = careHandoffHealthFields(record)
        if let conditions = record?.conditionsStatus == CatCareConditionsStatus.none ? NSLocalizedString("なし", comment: "") : nonEmpty(record?.conditions?.value) { fields.append((NSLocalizedString("持病", comment: ""), conditions)) }
        if fields.isEmpty, cat.healthStatus != .unknown {
            fields.append((NSLocalizedString("薬・アレルギー", comment: ""), cat.healthText))
        }
        if fields.isEmpty { fields.append((NSLocalizedString("薬・アレルギー", comment: ""), NSLocalizedString("未記入（飼い主に聞いてください）", comment: ""))) }
        return fields
    }

    /// For 「避難に備える」: one cat's sheet. What is shown follows the toggles;
    /// everything per cat comes from 「この子のこと」.
    static func evacuationShareFields(_ record: CatCareRecord?, legacy cat: EvacuationCat,
                                      household: CatCareHousehold?, planContact: String,
                                      disclosure: EvacuationDisclosure) -> [(String, String)] {
        let empty = NSLocalizedString("未記入", comment: "")
        var fields: [(String, String)] = [(NSLocalizedString("見分ける特徴", comment: ""), features(record, legacy: cat.features) ?? empty)]
        fields.append(evacuationFields(record)[0])
        if disclosure.food {
            let neverHadMeals = record?.meals.isEmpty ?? true
            let food = [mealsText(record), nonEmpty(record?.specialDiet?.value)].compactMap { $0 }
            let text = food.isEmpty ? (neverHadMeals ? nonEmpty(cat.food) : nil) : food.joined(separator: "\n")
            fields.append((NSLocalizedString("いつものごはん", comment: ""), text ?? empty))
        }
        if disclosure.handling {
            fields.append((NSLocalizedString("接し方・苦手なこと", comment: ""), pick(record?.temperament, cat.handling, empty: empty)))
        }
        if disclosure.medical {
            var health: [(String, String)] = []
            if let conditions = record?.conditionsStatus == CatCareConditionsStatus.none ? NSLocalizedString("なし", comment: "") : nonEmpty(record?.conditions?.value) { health.append((NSLocalizedString("持病", comment: ""), conditions)) }
            health += careHandoffHealthFields(record)
            if health.isEmpty {
                // Older entry from this tool only when it says something.
                health.append(cat.medicalStatus == .unknown ? (NSLocalizedString("病歴・薬", comment: ""), empty) : (NSLocalizedString("病歴・薬", comment: ""), cat.medicalText))
            }
            fields += health
        }
        if disclosure.contact {
            fields.append((NSLocalizedString("飼い主の連絡先", comment: ""), pick(household?.ownerContact, planContact, empty: empty)))
        }
        if disclosure.catCare { fields += evacuationFields(record).dropFirst() }
        return fields
    }

    /// For 「避難に備える」: what a shelter asks to see.
    static func evacuationFields(_ record: CatCareRecord?,
                                 today: CatCareDay? = CatCareDay(date: Date())) -> [(String, String)] {
        let empty = NSLocalizedString("未記入", comment: "")
        var about: [String] = []
        switch record?.sex?.value ?? .unknown {
        case .male: about.append(NSLocalizedString("オス", comment: ""))
        case .female: about.append(NSLocalizedString("メス", comment: ""))
        case .unknown: break
        }
        if let neutered = CatCareFormat.neutered(record?.neutered?.value, sex: record?.sex?.value) { about.append(neutered) }
        if let age = CatCareLostCat.age(record?.birthday?.value, today: today) { about.append(age) }
        if let latest = record?.activeWeights.first { about.append(CatCareFormat.weight(latest.grams)) }
        var fields: [(String, String)] = [(NSLocalizedString("性別・年齢・体重", comment: ""), about.isEmpty ? empty : about.joined(separator: NSLocalizedString("・", comment: "")))]
        let chip = (record?.microchip?.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        fields.append((NSLocalizedString("マイクロチップ番号", comment: ""), chip.isEmpty
                       ? (record?.microchipStatus == CatCareMicrochipStatus.none ? NSLocalizedString("入っていない", comment: "") : empty) : chip))
        let vaccinations = (record?.activeVaccinations ?? []).prefix(4).map { entry in
            var line = "\(entry.kind)（\(CatCareFormat.day(entry.givenOn))）"
            if let next = entry.nextDueOn { line += String(format: NSLocalizedString(" 次回 %@", comment: ""), "\(CatCareFormat.day(next))") }
            if record?.vaccinationProof(entry.id) != nil { line += NSLocalizedString(" 証明あり", comment: "") }
            return line
        }
        fields.append((NSLocalizedString("ワクチン", comment: ""), vaccinations.isEmpty
                       ? (record?.vaccinationStatus == CatCareVaccinationStatus.none ? NSLocalizedString("受けていない", comment: "") : empty)
                       : vaccinations.joined(separator: "\n")))
        return fields
    }

    /// For 「迷子のとき」: what the police, the health center and shelters ask.
    /// Shown in the app for reporting; none of it goes on the flyer by itself.
    static func lostCatReportFields(_ record: CatCareRecord?,
                                    today: CatCareDay? = CatCareDay(date: Date())) -> [(String, String)] {
        let empty = NSLocalizedString("未記入", comment: "")
        func text(_ value: String?) -> String {
            let trimmed = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? empty : trimmed
        }
        var fields: [(String, String)] = []
        let sex: String = switch record?.sex?.value ?? .unknown {
        case .male: NSLocalizedString("オス", comment: "")
        case .female: NSLocalizedString("メス", comment: "")
        case .unknown: empty
        }
        let neutered: String = CatCareFormat.neutered(record?.neutered?.value, sex: record?.sex?.value).map { NSLocalizedString("・", comment: "") + $0 } ?? ""
        fields.append((NSLocalizedString("性別", comment: ""), sex + neutered))
        fields.append((NSLocalizedString("年齢", comment: ""), CatCareLostCat.age(record?.birthday?.value, today: today) ?? empty))
        if let latest = record?.activeWeights.first {
            fields.append((NSLocalizedString("体重", comment: ""), CatCareFormat.weight(latest.grams) + "（\(CatCareFormat.day(latest.measuredOn))）"))
        }
        fields.append((NSLocalizedString("毛色", comment: ""), text(record?.coat?.value)))
        fields.append((NSLocalizedString("見分ける特徴", comment: ""), text(record?.marks?.value)))
        fields.append((NSLocalizedString("マイクロチップ番号", comment: ""), record?.microchipStatus == CatCareMicrochipStatus.none
                       ? NSLocalizedString("入っていない", comment: "") : text(record?.microchip?.value)))
        let indoor: String = switch record?.indoorOnly?.value ?? .unknown {
        case .yes: NSLocalizedString("室内飼い（外に慣れていない）", comment: "")
        case .no: NSLocalizedString("外にも出る", comment: "")
        case .unknown: empty
        }
        fields.append((NSLocalizedString("暮らし", comment: ""), indoor))
        let medications = (record?.activeMedications ?? []).map(\.name).filter { !$0.isEmpty }
        if !medications.isEmpty { fields.append((NSLocalizedString("飲んでいる薬", comment: ""), medications.joined(separator: NSLocalizedString("・", comment: "")))) }
        return fields
    }

    /// Newest first, with the change from the previous record:
    /// 「2026/10/20 4.20kg（前回から −0.10kg）」. Up to six lines.
    static func weightTrend(_ record: CatCareRecord?) -> [String]? {
        guard let weights = record?.activeWeights, !weights.isEmpty else { return nil }
        let recent = Array(weights.prefix(7))
        return recent.prefix(6).enumerated().map { index, entry in
            var line = CatCareFormat.day(entry.measuredOn) + " " + CatCareFormat.weight(entry.grams)
            if index + 1 < recent.count {
                let diff = entry.grams - recent[index + 1].grams
                let sign = diff > 0 ? "＋" : diff < 0 ? "−" : "±"
                if ReportUnits.english || ReportUnits.weight == "lb" {
                    let unit = ReportUnits.weight
                    let delta = String(format: "%.2f", ReportUnits.weightValue(grams: abs(diff), unit: unit))
                    line += String(format: NSLocalizedString("（前回から %@%@%@）", comment: ""), sign, delta, unit)
                } else {
                    line += "（前回から \(sign)\(String(format: "%.2f", Double(abs(diff)) / 1000))kg）"
                }
            }
            return line
        }
    }
}

// MARK: - 見分ける写真 kept by the tools before 11/9

/// 迷子のとき's draft key: a profile ID, or 「guest-tool-」 and the shared tool
/// cat ID. Other guest keys (an unregistered cat) have no 「この子のこと」.
enum LostCatCatCareKey {
    static func parse(_ key: String) -> (catID: UUID?, profileID: UUID?)? {
        if let profileID = UUID(uuidString: key) { return (nil, profileID) }
        let prefix = "guest-tool-"
        if key.hasPrefix(prefix), let catID = UUID(uuidString: String(key.dropFirst(prefix.count))) {
            return (catID, nil)
        }
        return nil
    }
}

extension EvacuationCat {
    /// The tool's own older photo for a role. The usual photo stands in for
    /// the face; the photo with the owner never does.
    func legacyIdentifyingPhoto(_ role: CatCarePhotoRole) -> String? {
        role == .face ? photos["face"] ?? photos["reference"] : photos["body"]
    }
}

extension CatCareToolPhotos {
    static func lostCat(key: String, draft: LostCatDraft) -> Self? {
        guard let ids = LostCatCatCareKey.parse(key) else { return nil }
        return Self(tool: "LostCat", catID: ids.catID, profileID: ids.profileID,
                    face: draft.faceFileName, body: draft.bodyFileName)
    }

    static func evacuation(_ cat: EvacuationCat) -> Self {
        Self(tool: "Evacuation", catID: cat.toolCatID ?? cat.id, profileID: cat.profileID.flatMap(UUID.init(uuidString:)),
             face: cat.legacyIdentifyingPhoto(.face), body: cat.legacyIdentifyingPhoto(.body))
    }

    /// 預けるとき kept one photo, 「渡す写真」: it was the face photo.
    static func care(_ cat: CareCat) -> Self {
        Self(tool: "CareHandoff", catID: cat.toolCatID ?? cat.id, profileID: cat.profileID.flatMap(UUID.init(uuidString:)),
             face: cat.photoName, body: nil)
    }

    /// Every tool's older photos, in no particular order (the rule orders them).
    static func all(lost: [String: LostCatDraft], evacuation: EvacuationPlan, care: CareHandoffPlan) -> [Self] {
        lost.keys.sorted().compactMap { key in lost[key].flatMap { Self.lostCat(key: key, draft: $0) } }
            + evacuation.cats.map { Self.evacuation($0) } + care.cats.map { Self.care($0) }
    }
}
