import Foundation
import AltSourceKit

/// Compile this same file against the two AltSourceKit revisions. Measure only JSON decoding
/// and preparation of the initial rows. Count all possible links outside the timer.
@main struct Measure {
    static func main() throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        var durations = [Double]()
        for iteration in 0..<7 {
            let start = Date()
            let catalog = try JSONDecoder().decode(ASRepository.self, from: data)
            let initial = catalog.apps.prefix(14).map { ($0.currentName, $0.iconURL) }
            durations.append(Date().timeIntervalSince(start) * 1000)
            if iteration == 0 {
                let links = catalog.apps.reduce(0) { $0 + ($1.iconURL == nil ? 0 : 1) }
                print("rows", catalog.apps.count, "icons", links, "initial URLs", Set(initial.compactMap { $0.1 }).count)
            }
        }
        print("median milliseconds", durations.sorted()[3])
    }
}
