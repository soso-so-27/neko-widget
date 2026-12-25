import Foundation

@main struct VerifyAgeAssurance {
    static func main() {
        typealias Policy = AgeAssurancePolicy
        precondition(Policy.minimumAge == 13 && Policy.ageGates == [13, 16, 18])

        // Apple's sandbox cases ("Testing age assurance in sandbox").
        precondition(Policy.verdict(for: .range(lowerBound: nil, upperBound: 12)) == .underMinimumAge,
                     "Under 13 must be covered")
        precondition(Policy.verdict(for: .range(lowerBound: 13, upperBound: 15)) == .open)
        precondition(Policy.verdict(for: .range(lowerBound: 16, upperBound: 17)) == .open)
        precondition(Policy.verdict(for: .range(lowerBound: 18, upperBound: nil)) == .open)

        // The reference's reading of the bound: the gate above the person's age.
        precondition(Policy.verdict(for: .range(lowerBound: nil, upperBound: 13)) == .underMinimumAge)

        // A region's own categories may reach past 13: not known to be under it.
        precondition(Policy.verdict(for: .range(lowerBound: nil, upperBound: 15)) == .open)
        precondition(Policy.verdict(for: .range(lowerBound: 13, upperBound: 13)) == .open)
        precondition(Policy.verdict(for: .range(lowerBound: nil, upperBound: nil)) == .open)
        precondition(Policy.verdict(for: .declined) == .open, "Declining never closes the app")

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 86_400
        precondition(Policy.asksNow(clearedAt: nil, now: now), "A first launch asks")
        precondition(!Policy.asksNow(clearedAt: now.addingTimeInterval(-29 * day), now: now))
        precondition(Policy.asksNow(clearedAt: now.addingTimeInterval(-30 * day), now: now))
        precondition(Policy.asksNow(clearedAt: now.addingTimeInterval(60), now: now), "A clock set back asks again")
        print("Age assurance policy checks passed")
    }
}
