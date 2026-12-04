//
//  ResetView.swift
//  Feather
//
//  Created by samara on 19.06.2025.
//

import SwiftUI
import NimbleViews
import Nuke
import CoreData

// MARK: - View
struct ResetView: View {
	// MARK: Body
    var body: some View {
		NBList( ("Reset")) {
			_cache()
			_coredata()
			_all()
		}
    }
	
	private func _cacheSize() -> String {
		var totalCacheSize = URLCache.shared.currentDiskUsage
		if let nukeCache = ImagePipeline.shared.configuration.dataCache as? DataCache {
			totalCacheSize += nukeCache.totalSize
		}
		return "\(ByteCountFormatter.string(fromByteCount: Int64(totalCacheSize), countStyle: .file))"
	}
	
	static func resetAlert(
		title: String,
		message: String = "",
		action: @escaping () throws -> Void
	) {
		let action = UIAlertAction(
			title:  String.localized("Proceed"),
			style: .destructive
		) { _ in
			do {
				try action()
				UIApplication.shared.suspendAndReopen()
			} catch {
				UIAlertController.showAlertWithOk(title: .localized("Error"), message: error.localizedDescription)
			}
		}
		
		let style: UIAlertController.Style = UIDevice.current.userInterfaceIdiom == .pad
		? .alert
		: .actionSheet
		
		var msg = ""
		if !message.isEmpty { msg = message + "\n" }
		msg.append( String.localized("This action cannot be undone. Would you like to proceed?"))
	
		UIAlertController.showAlertWithCancel(
			title: title,
			message: msg,
			style: style,
			actions: [action]
		)
	}
}

// MARK: - View extension
extension ResetView {
	@ViewBuilder
	private func _cache() -> some View {
		Section {
			Button("Reset Work Cache", systemImage: "xmark.rectangle.portrait") {
				Self.resetAlert(title: "Reset Work Cache") {
					Self.clearWorkCache()
				}
			}
			
			Button("Reset Network Cache", systemImage: "xmark.rectangle.portrait") {
				Self.resetAlert(
					title: "Reset Network Cache",
					message: _cacheSize()
				) {
					Self.clearNetworkCache()
				}
			}
		}
	}
	
	@ViewBuilder
	private func _coredata() -> some View {
		Section {
			Button("Reset My Sources", systemImage: "xmark.circle") {
				Self.resetAlert(
					title: .localized("Reset My Sources"),
					message: String(Storage.shared.getPersonalSources().count)
				) {
					try Self.resetSources()
				}
			}
			
			Button("Reset Signed Apps", systemImage: "xmark.circle") {
				Self.resetAlert(
					title: "Reset Signed Apps",
					message: Storage.shared.countContent(for: Signed.self)
				) {
					Self.deleteSignedApps()
				}
			}
			
			Button("Reset Imported Apps", systemImage: "xmark.circle") {
				Self.resetAlert(
					title: "Reset Imported Apps",
					message: Storage.shared.countContent(for: Imported.self)
				) {
					Self.deleteImportedApps()
				}
			}
			
			Button("Reset Certificates", systemImage: "xmark.circle") {
				Self.resetAlert(
					title: "Reset Certificates",
					message: Storage.shared.countContent(for: CertificatePair.self)
				) {
					try Self.resetCertificates()
				}
			}
		}
	}
	
	@ViewBuilder
	private func _all() -> some View {
		Section {
			Button("Reset Settings", systemImage: "xmark.octagon") {
				Self.resetAlert(title: "Reset Settings") {
					Self.resetUserDefaults()
				}
			}
			
			Button("Reset All", systemImage: "xmark.octagon") {
				Self.resetAlert(title: "Reset All") {
					try Self.resetAll()
				}
			}
		}
		.foregroundStyle(.red)
	}
}

// MARK: - View extension: reset
extension ResetView {
	static func clearWorkCache() {
		let fileManager = FileManager.default
		let tmpDirectory = fileManager.temporaryDirectory
		
		if let files = try? fileManager.contentsOfDirectory(atPath: tmpDirectory.path()) {
			for file in files {
				try? fileManager.removeItem(atPath: tmpDirectory.appendingPathComponent(file).path())
			}
		}
	}
	
	static func clearNetworkCache() {
		URLCache.shared.removeAllCachedResponses()
		HTTPCookieStorage.shared.removeCookies(since: Date.distantPast)
		
		if let dataCache = ImagePipeline.shared.configuration.dataCache as? DataCache {
			dataCache.removeAll()
		}
		
		if let imageCache = ImagePipeline.shared.configuration.imageCache as? Nuke.ImageCache {
			imageCache.removeAll()
		}
	}
	
	static func resetSources() throws {
		let context = Storage.shared.context
		for source in Storage.shared.getPersonalSources() {
			context.delete(source)
		}
		try context.save()
	}
	
	static func deleteSignedApps() {
		Storage.shared.clearContext(request: Signed.fetchRequest())
		try? FileManager.default.removeFileIfNeeded(at: FileManager.default.signed)
	}
	
	static func deleteImportedApps() {
		Storage.shared.clearContext(request: Imported.fetchRequest())
		try? FileManager.default.removeFileIfNeeded(at: FileManager.default.unsigned)
	}
	
	static func resetCertificates(resetAll: Bool = false) throws {
		if !resetAll { UserDefaults.standard.set(0, forKey: "feather.selectedCert") }
		try CertificatePasswords.remove()
		Storage.shared.clearContext(request: CertificatePair.fetchRequest())
		try? FileManager.default.removeFileIfNeeded(at: FileManager.default.certificates)
	}
	
	static func resetUserDefaults() {
		UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
	}
	
	static func resetAll() throws {
		try resetCertificates(resetAll: true)
		clearWorkCache()
		clearNetworkCache()
		Storage.shared.clearContext(request: AltSource.fetchRequest())
		deleteSignedApps()
		deleteImportedApps()
		resetUserDefaults()
	}
}
