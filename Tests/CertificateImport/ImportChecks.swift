import Foundation

@main
struct ImportChecks {
    static func main() throws {
        let key = URL(fileURLWithPath: "/test/Sample.P12")
        let secondKey = URL(fileURLWithPath: "/test/Another.p12")
        let profile = URL(fileURLWithPath: "/test/Profile.mobileprovision")
        let secondProfile = URL(fileURLWithPath: "/test/NEW.MOBILEPROVISION")
        let other = URL(fileURLWithPath: "/test/notes.pdf")
        var files = CertificateImportSelection()
        precondition(!files.isComplete && files.password == "1" && files.nickname.isEmpty)
        precondition(files.select([profile, key], for: .both) == .importPair)
        precondition(files.certificate == key && files.profile == profile && files.isComplete)
        precondition(files.select([], for: .both) == .cancelled)
        for invalid in [[key], [secondProfile], [key, secondKey], [profile, secondProfile],
                        [key, other], [key, profile, other], [key, key], [profile, profile]] {
            precondition(files.select(invalid, for: .both) == .invalid)
            precondition(files.certificate == key && files.profile == profile)
        }
        files.password = ""
        files.nickname = "أفق"
        precondition(files.select([secondKey, secondProfile], for: .both) == .importPair)
        precondition(files.certificate == secondKey && files.profile == secondProfile)
        precondition(files.password.isEmpty && files.nickname == "أفق")
        files = CertificateImportSelection()
        precondition(files.select([key], for: .profile) == .invalid)
        precondition(files.select([profile], for: .certificate) == .invalid)
        precondition(files.select([key], for: .certificate) == .selected && !files.isComplete)
        precondition(files.select([profile], for: .profile) == .selected && files.isComplete)
        files.password = "custom value"
        precondition(files.select([secondProfile], for: .profile) == .selected)
        precondition(files.certificate == key && files.profile == secondProfile && files.password == "custom value")

        let now = Date()
        let plist: [String: Any] = [
            "AppIDName":"Example", "CreationDate":now, "Platform":["iOS"],
            "ExpirationDate":now.addingTimeInterval(3600), "Name":"Sample",
            "TeamIdentifier":["TEST"], "TeamName":"Test", "TimeToLive":1,
            "UUID":UUID().uuidString, "Version":1, "DeveloperCertificates":[Data([1,2,3])]
        ]
        let xml = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let sample = Data([0x30,0x82,0xff]) + xml + Data([0xff,0x00,0x1a])
        precondition(CertificateReader.parseData(sample)?.DeveloperCertificates == [Data([1,2,3])])
        precondition(CertificateReader.parseData(Data("<?xml".utf8)) == nil)
        print("Ofuq certificate import checks passed")
    }
}
