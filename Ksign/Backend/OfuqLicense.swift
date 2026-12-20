//
//  OfuqLicense.swift
//  Ofuq
//
//  Ofuq app protection. Every time the app opens (and comes back to the front, at most every few
//  minutes) it tells ofuq-store.com which certificate signed it: the Team ID and team name in its
//  embedded.mobileprovision, plus a random id for this install kept in the keychain.
//
//  The owner sees every team and device on the Wasl page ("حماية التطبيق"). A copy re-signed with
//  someone else's certificate shows up there as an unknown team, and the owner can block that team or
//  that device, or allow only his own teams. A blocked copy gets the lock screen (OfuqLockView).
//
//  Only an explicit "blocked" answer locks the app. No network or a server error never locks a copy
//  that was not blocked before, so subscribers are not locked out by an outage. A blocked copy stays
//  locked offline until the server answers "allowed" again.
//

import Foundation
import UIKit
import Security

final class OfuqLicense: ObservableObject {
	static let shared = OfuqLicense()

	/// The message of the lock screen; nil while the app is allowed.
	@Published private(set) var blockedMessage: String?
	/// Where the lock screen's button goes.
	@Published private(set) var contact: String = Ofuq.telegramChannel
	@Published private(set) var isChecking = false

	private static let _blockedKey = "ofuq.license.blockedMessage"
	private static let _contactKey = "ofuq.license.contact"
	private static let _keychainService = "ofuq.license"
	private static let _keychainAccount = "installId"
	/// Coming back to the front checks again only after this long.
	private static let _minInterval: TimeInterval = 5 * 60

	private var _lastCheck: Date?

	private init() {
		blockedMessage = UserDefaults.standard.string(forKey: Self._blockedKey)
		contact = UserDefaults.standard.string(forKey: Self._contactKey) ?? Ofuq.telegramChannel
	}

	/// A short code for this install, shown on the lock screen so a subscriber can send it to the owner.
	var installId: String { Self._installId() }

	/// Asks the server. Quiet: a failure only keeps the current state.
	func check(force: Bool = false) {
		DispatchQueue.main.async {
			guard !self.isChecking else { return }
			if !force, let last = self._lastCheck, Date().timeIntervalSince(last) < Self._minInterval { return }
			self._lastCheck = Date()
			self.isChecking = true

			guard let url = URL(string: Ofuq.licenseCheck),
				  let body = try? JSONSerialization.data(withJSONObject: Self._payload())
			else {
				self.isChecking = false
				return
			}

			var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
			request.httpMethod = "POST"
			request.setValue("application/json", forHTTPHeaderField: "Content-Type")
			request.setValue("application/json", forHTTPHeaderField: "Accept")
			request.httpBody = body

			URLSession.shared.dataTask(with: request) { data, response, _ in
				var status: String?
				var message: String?
				var contact: String?
				if
					(response as? HTTPURLResponse)?.statusCode == 200,
					let data,
					let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
				{
					status = json["status"] as? String
					message = json["message"] as? String
					contact = json["contact"] as? String
				}
				DispatchQueue.main.async {
					self.isChecking = false
					switch status {
					case "blocked":
						self._setBlocked(message ?? "هذه النسخة من أفق غير مرخّصة.", contact: contact)
					case "allowed":
						self._setBlocked(nil, contact: nil)
					default:
						break // no network or a server error: nothing changes
					}
				}
			}.resume()
		}
	}

	private func _setBlocked(_ message: String?, contact: String?) {
		let defaults = UserDefaults.standard
		if let message {
			defaults.set(message, forKey: Self._blockedKey)
		} else {
			defaults.removeObject(forKey: Self._blockedKey)
		}
		if let contact, URL(string: contact)?.scheme == "https" {
			defaults.set(contact, forKey: Self._contactKey)
			self.contact = contact
		}
		if blockedMessage != message {
			blockedMessage = message
		}
	}

	// MARK: - What the app sends

	private static func _payload() -> [String: Any] {
		let info = Bundle.main.infoDictionary ?? [:]
		var payload: [String: Any] = [
			"installId": _installId(),
			"bundleId": Bundle.main.bundleIdentifier ?? "",
			"version": "\(info["CFBundleShortVersionString"] as? String ?? "")(\(info["CFBundleVersion"] as? String ?? ""))",
			"model": _deviceModel(),
			"os": "iOS \(UIDevice.current.systemVersion)",
		]
		if let profile = _embeddedProfile() {
			payload["teamId"] = (profile["TeamIdentifier"] as? [String])?.first ?? ""
			payload["teamName"] = profile["TeamName"] as? String ?? ""
			payload["profileName"] = profile["Name"] as? String ?? ""
			payload["profileUuid"] = profile["UUID"] as? String ?? ""
			payload["allDevices"] = profile["ProvisionsAllDevices"] as? Bool ?? false
			payload["deviceCount"] = (profile["ProvisionedDevices"] as? [String])?.count ?? 0
			if let expires = profile["ExpirationDate"] as? Date {
				payload["profileExpires"] = Int(expires.timeIntervalSince1970 * 1000)
			}
		}
		return payload
	}

	/// The provisioning profile the app was signed with (nil for TrollStore and the simulator).
	private static func _embeddedProfile() -> [String: Any]? {
		guard
			let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
			let data = try? Data(contentsOf: url),
			let start = data.range(of: Data("<?xml".utf8)),
			let end = data.range(of: Data("</plist>".utf8), options: [], in: start.lowerBound..<data.endIndex)
		else {
			return nil
		}
		let xml = data.subdata(in: start.lowerBound..<end.upperBound)
		return (try? PropertyListSerialization.propertyList(from: xml, options: [], format: nil)) as? [String: Any]
	}

	private static func _deviceModel() -> String {
		var info = utsname()
		uname(&info)
		return withUnsafeBytes(of: &info.machine) { raw in
			String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
		}
	}

	// MARK: - Install id (keychain, so it stays the same after the app is deleted and installed again)

	private static func _installId() -> String {
		if let existing = _readKeychain() { return existing }
		let fresh = UUID().uuidString
		_writeKeychain(fresh)
		return _readKeychain() ?? fresh
	}

	private static func _readKeychain() -> String? {
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: _keychainService,
			kSecAttrAccount as String: _keychainAccount,
			kSecReturnData as String: true,
			kSecMatchLimit as String: kSecMatchLimitOne,
		]
		var result: AnyObject?
		guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
			  let data = result as? Data,
			  let text = String(data: data, encoding: .utf8),
			  !text.isEmpty
		else {
			return nil
		}
		return text
	}

	private static func _writeKeychain(_ value: String) {
		let query: [String: Any] = [
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: _keychainService,
			kSecAttrAccount as String: _keychainAccount,
			kSecValueData as String: Data(value.utf8),
			kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
		]
		SecItemAdd(query as CFDictionary, nil)
	}
}
