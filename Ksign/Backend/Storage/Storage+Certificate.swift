//
//  Storage+Certificate.swift
//  Feather
//
//  Created by samara on 16.04.2025.
//

import CoreData
import UIKit.UIImpactFeedbackGenerator
import ZsignSwift

// MARK: - Class extension: certificate
extension Storage {
	@MainActor
	func addCertificate(
		uuid: String,
		password: String? = nil,
		nickname: String? = nil,
		ppq: Bool = false,
		expiration: Date
	) throws {
		let generator = UIImpactFeedbackGenerator(style: .light)
		
		if let password { try CertificatePasswords.store(password, for: uuid) }
		let new = CertificatePair(context: context)
		new.uuid = uuid
		new.date = Date()
		new.ppQCheck = ppq
		new.expiration = expiration
		new.nickname = nickname
		
		do {
			try context.save()
		} catch {
			context.delete(new)
			try? CertificatePasswords.remove(uuid)
			throw error
		}
		generator.impactOccurred()
	}

	/// A locked or unavailable keychain leaves the old record intact for the next launch.
	func migrateCertificatePasswords() {
		let request: NSFetchRequest<CertificatePair> = CertificatePair.fetchRequest()
		request.predicate = NSPredicate(format: "password != nil")
		guard let pairs = try? context.fetch(request) else { return }
		for pair in pairs {
			guard let id = pair.uuid, let old = pair.password else { continue }
			do {
				try CertificatePasswords.store(old, for: id)
				pair.password = nil
				try context.save()
			} catch {
				pair.password = old
			}
		}
	}

	func signingPassword(for cert: CertificatePair) throws -> String {
		if let legacy = cert.password { return legacy }
		guard let id = cert.uuid else { throw CocoaError(.fileReadCorruptFile) }
		return try CertificatePasswords.read(id) ?? ""
	}

    func revokagedCertificate(for cert: CertificatePair) {
        guard !cert.revoked, let password = try? signingPassword(for: cert) else { return }
		print("Checking revokage for \(cert.nickname ?? "Unknown")")
        Zsign.checkRevokage(
            provisionPath: Storage.shared.getFile(.provision, from: cert)?.path ?? "",
            p12Path: Storage.shared.getFile(.certificate, from: cert)?.path ?? "",
            p12Password: password
        ) { (status, _, _) in
            if status == 1 {
                DispatchQueue.main.async {
                    cert.revoked = true
                    Storage.shared.saveContext()
                }
            }
        }
    }
    
    func getProvisionFileDecoded(for cert: CertificatePair) -> Certificate? {
        guard let url = getFile(.provision, from: cert) else {
            return nil
        }
        
        let read = CertificateReader(url)
        return read.decoded
    }
    
	func deleteCertificate(for cert: CertificatePair) {
		do {
			if cert.p12Data == nil && cert.provisionData == nil {
				if let url = getUuidDirectory(for: cert) {
					try FileManager.default.removeItem(at: url)
				}
			}
			if let id = cert.uuid { try CertificatePasswords.remove(id) }
			context.delete(cert)
			saveContext()
		} catch {
			print(error)
		}
	}
		
	enum FileRequest: String {
		case certificate = "p12"
		case provision = "mobileprovision"
	}
	
	func getFile(_ type: FileRequest, from cert: CertificatePair) -> URL? {
		guard let url = getUuidDirectory(for: cert) else {
			return nil
		}
		
		return FileManager.default.getPath(in: url, for: type.rawValue)
	}
	
	func getUuidDirectory(for cert: CertificatePair) -> URL? {
		guard let uuid = cert.uuid else {
			return nil
		}
		
		return FileManager.default.certificates(uuid)
	}
}
