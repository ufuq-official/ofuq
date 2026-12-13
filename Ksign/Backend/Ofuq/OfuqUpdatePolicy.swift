import Foundation

/// The App Store marketing version is a tuple of integers. Comparing text would
/// sort 1.10 before 1.8. Do not treat a malformed response as an instruction.
struct OfuqReleaseNumber: Comparable {
    private let values: [Int]

    init?(_ string: String) {
        guard string.utf8.count <= 17 else { return nil }
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) else { return nil }
        var numbers = [Int]()
        for part in parts {
            guard (1...5).contains(part.count),
                  part.utf8.allSatisfy({ (48...57).contains($0) }),
                  let number = Int(part) else { return nil }
            numbers.append(number)
        }
        if numbers.count == 2 { numbers.append(0) }
        values = numbers
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.values.lexicographicallyPrecedes(rhs.values)
    }
}

struct OfuqUpdatePolicy: Decodable, Equatable {
    let product: String
    let revision: Int
    let minimumVersion: String

    static let maxBytes = 4096
    // Ofuq 1.8 and 1.9 read the ofuq-1.8 branch of the repository. From Ofuq 2 the site serves the policy,
    // so the repository can be private.
    static let endpoint = URL(string: "https://ofuq-store.com/api/app/policy")!

    static func parse(_ data: Data?) -> Self? {
        guard let data, data.count <= maxBytes,
              let policy = try? JSONDecoder().decode(Self.self, from: data),
              policy.product == "ofuq-ios", (1...2_147_483_647).contains(policy.revision),
              OfuqReleaseNumber(policy.minimumVersion) != nil else { return nil }
        return policy
    }

    /// Preserve an existing requirement through network errors or stale CDN responses.
    /// A higher revision can lower the minimum again to undo a rollout.
    static func effective(saved: Self?, received: Data?) -> Self? {
        guard let next = parse(received) else { return saved }
        if let saved, next.revision <= saved.revision { return saved }
        return next
    }

    func blocks(installed: String) -> Bool {
        guard let current = OfuqReleaseNumber(installed),
              let minimum = OfuqReleaseNumber(minimumVersion) else { return false }
        return current < minimum
    }
}
