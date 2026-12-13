import Foundation

/// The system picker supplies local copies. Only a complete, valid pair replaces both selections.
struct CertificateImportSelection {
    enum Picker: String, Identifiable {
        case both, certificate, profile
        var id: String { rawValue }
    }

    enum Outcome: Equatable {
        case cancelled, invalid, selected, importPair
    }

    private(set) var certificate: URL?
    private(set) var profile: URL?
    var password = "1"
    var nickname = ""

    var isComplete: Bool { certificate != nil && profile != nil }

    mutating func select(_ urls: [URL], for picker: Picker) -> Outcome {
        guard !urls.isEmpty else { return .cancelled }
        guard urls.allSatisfy({ $0.isFileURL && !$0.hasDirectoryPath }) else { return .invalid }
        let p12 = urls.first { $0.pathExtension.lowercased() == "p12" }
        let provision = urls.first { $0.pathExtension.lowercased() == "mobileprovision" }
        switch picker {
        case .both:
            guard urls.count == 2, let p12, let provision else { return .invalid }
            certificate = p12
            profile = provision
            return .importPair
        case .certificate:
            guard urls.count == 1, let p12 else { return .invalid }
            certificate = p12
        case .profile:
            guard urls.count == 1, let provision else { return .invalid }
            profile = provision
        }
        return .selected
    }
}
