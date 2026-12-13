import Foundation
import AltSourceKit

/// Compile alongside AltSourceKit, then pass one or more local feed snapshots as arguments.
/// Only JSON is read. This test does not download software or contact the supplied URLs.
@main struct FeedChecks {
    static func decode(_ data: Data) throws -> ASRepository {
        try JSONDecoder().decode(ASRepository.self, from: data)
    }
    static func main() throws {
        let keys = ["iconURL", "iconUrl", "icon", "artworkURL", "artworkUrl", "artworkUrl512", "artworkUrl100", "artworkUrl60"]
        for key in keys {
            let field = "https://example.org/images/\(key).png"
            let row = [key: field, "name": "Cinemana X", "bundleIdentifier": "test.x",
                       "downloadURL": "https://example.org/original.ipa", "version": "1.7"]
            let data = try JSONSerialization.data(withJSONObject: ["apps": [row]])
            let app = try decode(data).apps[0]
            precondition(app.iconURL?.absoluteString == field && app.currentName == "Cinemana X")
            precondition(app.currentDownloadUrl?.absoluteString == row["downloadURL"] && app.currentVersion == "1.7")
            print("PASS \(key), unchanged download, title and version")
        }
        let mixed = #"{"apps":[{"name":"Original","iconURL":"https://a.example.com/original","icon":"https://a.example.com/fallback","bundleId":"example.app","id":"1","trackId":"12"},{"name":"Original","icon":false,"id":2,"artworkURL":"https://b.example.org/img"}]}"#
        let items = try decode(Data(mixed.utf8)).apps
        precondition(items.count == 2 && items[0].artworkBundleID == "example.app" && items[0].artworkStoreID == 12)
        precondition(items[0].iconURL?.lastPathComponent == "original" && items[0].alternateIconURLs.first?.lastPathComponent == "fallback")
        precondition(items[1].iconURL?.lastPathComponent == "img" && items[1].artworkItemID != items[0].artworkItemID)
        print("PASS malformed alternate, distinct IDs and original precedence")
        for path in CommandLine.arguments.dropFirst() {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let rows = try decode(data).apps
            let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            let input = json["apps"] as! [[String: Any]]
            precondition(rows.count == input.count)
            for (app,row) in zip(rows,input) {
                if let original = (row["iconURL"] ?? row["icon"]) as? String, let url = URL(string: original) {
                    precondition(app.iconURL == url)
                }
                if let original = row["downloadURL"] as? String, let url = URL(string: original) {
                    precondition(app.downloadURL == url)
                }
            }
            print("PASS \(rows.count) decoded, \(rows.compactMap(\.iconURL).count) icons, \(Set(rows.compactMap(\.artworkItemID)).count) distinct feed IDs")
        }
    }
}
