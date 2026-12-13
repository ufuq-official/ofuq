import Foundation

@main struct PolicyChecks {
    static func main() throws {
        var total = 0
        func check(_ value: Bool, _ label: String) {
            guard value else { fatalError("Failed: " + label) }
            total += 1
            print("PASS " + label)
        }
        let config = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        guard let policy = OfuqUpdatePolicy.parse(config) else { fatalError("Invalid production policy") }
        func response(_ minimum: String, revision: Int = 2, product: String = "ofuq-ios") -> Data {
            Data("{\"product\":\"\(product)\",\"revision\":\(revision),\"minimumVersion\":\"\(minimum)\"}".utf8)
        }
        let initial = OfuqUpdatePolicy.parse(response("1.8", revision: 1))!
        check(OfuqReleaseNumber(policy.minimumVersion) != nil, "published format")
        for version in ["1.0", "1.6", "1.7", "1.7.99"] {
            check(initial.blocks(installed: version), "gate below minimum " + version)
        }
        for version in ["1.8", "1.8.0", "1.8.1", "1.9", "1.10", "2.0"] {
            check(!initial.blocks(installed: version), "allow " + version)
        }
        let next = OfuqUpdatePolicy.effective(saved: initial, received: response("1.9"))!
        check(next.blocks(installed: "1.8"), "future rollout on 1.8")
        check(!next.blocks(installed: "1.9"), "new version can enter")
        check(OfuqUpdatePolicy.effective(saved: next, received: config) == (policy.revision > next.revision ? policy : next), "reject stale revision")
        check(OfuqUpdatePolicy.effective(saved: next, received: response("1.7", revision: 2)) == next, "same revision cannot change requirement")
        check(OfuqUpdatePolicy.effective(saved: next, received: response("1.8", revision: 3))?.blocks(installed: "1.8") == false, "controlled rollback")
        check(OfuqUpdatePolicy.effective(saved: next, received: nil) == next, "offline preserves last requirement")
        check(OfuqUpdatePolicy.effective(saved: nil, received: nil) == nil, "first run offline")
        for invalid in [Data("<html>".utf8), Data(count: 5000), response("1"), response("1."), response("2..3"),
                        response("1.2.3.4"), response("-1.2"), response("1.9-beta"), response("1.9", revision: 0),
                        response("1.9", product: "other"), response("999999999.1")] {
            check(OfuqUpdatePolicy.effective(saved: initial, received: invalid) == initial, "invalid payload ignored")
        }
        check(OfuqUpdatePolicy.endpoint.scheme == "https" && OfuqUpdatePolicy.endpoint.host == "raw.githubusercontent.com", "fixed HTTPS endpoint")
        print("Ofuq update checks complete: \(total)")
    }
}
