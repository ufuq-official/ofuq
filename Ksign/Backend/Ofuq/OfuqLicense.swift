//
//  OfuqLicense.swift
//  Ofuq
//
//  Ofuq 2 activation. The first time the app opens it asks for the activation code written on the
//  customer's payment receipt (Wasl). ofuq-store.com checks the code against the receipts: it must exist,
//  not be cancelled and not be expired, and it works on one device. The app then gets a session, kept in
//  the keychain of this device only.
//
//  Every launch (and when the app comes back to the front, at most every few minutes) the session is
//  checked again. The server can answer that the code was cancelled, the subscription expired, or this
//  device / this certificate was blocked: the app then shows the lock screen (OfuqLockView).
//
//  When the owner opens Ofuq only for certificates he approved ("القفل الكامل" in Wasl), a right code with a
//  new certificate waits for him: the app keeps the code in the keychain, shows the waiting screen, and sends
//  the code again every few seconds while that screen is up and whenever Ofuq is opened. It opens by itself
//  once he approves; nothing has to be deleted or typed again. A device that was locked also asks again each
//  time it is opened, so lifting a ban in Wasl is enough to open it.
//
//  The store's content (sources, banners, cards, the Ofuq catalog and every download) is only served
//  by the site with a valid session. So a copy with this screen removed still gets nothing from Ofuq.
//
//  The app also sends which certificate signed it (Team ID and name from embedded.mobileprovision), so
//  the owner sees copies re-signed by someone else in Wasl > "حماية التطبيق".
//
//  Offline: an activated device keeps working for a few days since the last successful check, then
//  needs the internet once to check again.
//
//  Every answer is signed by the site (see OfuqSignature) and carries the random nonce of its request: an
//  answer that isn't, or was changed on the way, counts as no answer. The signed answer also brings the
//  owner's messages (OfuqMessages), and tells a new device it can take over a code that is on another device
//  ("transfer", once every 30 days: the old device then locks and says the subscription moved).
//

import Foundation
import UIKit
import Security

final class OfuqLicense: ObservableObject {
	static let shared = OfuqLicense()

	enum State: Equatable {
		/// First check of this launch, nothing known yet.
		case checking
		case allowed
		/// No (valid) session: the code has to be entered.
		case needsActivation
		/// The code is right, and the owner still has to approve this copy's certificate.
		case waitingApproval
		/// Locked, with the server's message.
		case locked(String)
	}

	@Published private(set) var state: State = .checking
	@Published private(set) var isBusy = false
	/// The code in the activation screen's field; a code that waits for the owner's approval is filled in again.
	@Published var code = ""
	/// A message under the code field (wrong code, code in use, ...).
	@Published private(set) var activationError: String?
	/// Where the lock screen's button goes.
	@Published private(set) var contact: String = Ofuq.telegramChannel
	/// The customer's name and the end of the subscription, from the receipt.
	@Published private(set) var customerName = ""
	@Published private(set) var expires: Date?
	/// The code typed is on another device and can be moved here (see `activate(code:transfer:)`).
	@Published private(set) var canTransfer = false
	/// The subscription was moved to another device: said on the activation screen of this one.
	@Published private(set) var movedNotice: String?

	private static let _lastOkKey = "ofuq.license.lastOk"
	private static let _lockedKey = "ofuq.license.locked"
	private static let _contactKey = "ofuq.license.contact"
	private static let _nameKey = "ofuq.license.name"
	private static let _expiresKey = "ofuq.license.expires"
	private static let _movedKey = "ofuq.license.moved"
	private static let _keychainService = "ofuq.license"
	private static let _installAccount = "installId"
	private static let _sessionAccount = "session"
	/// The code that waits for the owner's approval.
	private static let _waitingAccount = "waitingCode"
	/// Coming back to the front checks again only after this long.
	private static let _minInterval: TimeInterval = 5 * 60
	/// The same while the owner's approval is awaited.
	private static let _waitingInterval: TimeInterval = 5
	/// How long an activated device works without reaching the site.
	private static let _offlineGrace: TimeInterval = 3 * 24 * 3600
	private static let _offlineMessage = "أفق يحتاج اتصال بالإنترنت حتى يتحقق من اشتراكك. اتصل بالإنترنت واضغط \"تحقق مرة ثانية\"."
	/// An answer came, but not signed by ofuq-store.com (something on the network changed it).
	private static let _refusedMessage = "وصل رد مو من سيرفر أفق، فما انقبل. إذا تستعمل VPN أو بروكسي أو برنامج يعدّل الاتصال، طفّيه وحاول مرة ثانية."

	private var _lastCheck: Date?

	private init() {
		let defaults = UserDefaults.standard
		contact = defaults.string(forKey: Self._contactKey) ?? Ofuq.telegramChannel
		customerName = defaults.string(forKey: Self._nameKey) ?? ""
		let expiresMs = defaults.double(forKey: Self._expiresKey)
		expires = expiresMs > 0 ? Date(timeIntervalSince1970: expiresMs / 1000) : nil
		movedNotice = defaults.string(forKey: Self._movedKey)
		let waitingCode = Self._readKeychain(Self._waitingAccount)
		code = waitingCode ?? ""

		if let locked = defaults.string(forKey: Self._lockedKey) {
			state = .locked(locked)
		} else if Self._session() == nil {
			state = waitingCode == nil ? .needsActivation : .waitingApproval
		} else if Self._withinGrace() {
			// Opens at once; the check runs right after.
			state = .allowed
		} else {
			state = .checking
		}
	}

	// MARK: - Links of the store (used by Ofuq.swift)

	/// The store content list `name` for this device, or "" without a session (nothing is loaded then).
	static func feedURL(_ name: String) -> String {
		guard let session = _session() else { return "" }
		return "\(Ofuq.api)/feed/\(name)?s=\(session)"
	}

	/// A short code for this install, shown on the lock screen so a subscriber can send it to the owner.
	var installId: String { Self._installId() }

	/// This device's session, for the site's other requests (asking for an app).
	static func currentSession() -> String? {
		_session()
	}

	// MARK: - Subscription

	/// Whole days until the subscription ends (0 once it ended), nil when the receipt gives no end.
	var daysLeft: Int? {
		guard let expires else { return nil }
		let seconds = expires.timeIntervalSinceNow
		return seconds <= 0 ? 0 : Int((seconds / 86_400).rounded(.up))
	}

	/// Three days or less left (the account button shows a badge, see StoreAccountButton).
	var endsSoon: Bool {
		guard let daysLeft else { return false }
		return daysLeft <= 3
	}

	private static let _reminderIDs = ["ofuq.subscription.3d", "ofuq.subscription.1d"]

	/// Reminders 3 days and 1 day before the subscription ends, moved when the receipt is renewed.
	private func _scheduleReminders() {
		OfuqNotifications.cancel(Self._reminderIDs)
		guard let expires, expires > Date() else { return }
		OfuqNotifications.post(
			id: Self._reminderIDs[0],
			title: .localized("Subscription Ends Soon"),
			body: .localized("Your Ofuq subscription ends in 3 days. Renew it to keep the store and updates."),
			at: expires.addingTimeInterval(-3 * 86_400),
			action: .account
		)
		OfuqNotifications.post(
			id: Self._reminderIDs[1],
			title: .localized("Subscription Ends Tomorrow"),
			body: .localized("Your Ofuq subscription ends tomorrow. Renew it to keep the store and updates."),
			at: expires.addingTimeInterval(-86_400),
			action: .account
		)
	}

	// MARK: - Checking

	/// Asks the site whether this device may use Ofuq. `completion` runs on the main queue once it is known
	/// (or nothing was asked).
	func check(force: Bool = false, completion: (() -> Void)? = nil) {
		DispatchQueue.main.async {
			guard !self.isBusy else {
				completion?()
				return
			}
			let interval = self.state == .waitingApproval ? Self._waitingInterval : Self._minInterval
			if !force, let last = self._lastCheck, Date().timeIntervalSince(last) < interval {
				completion?()
				return
			}
			var payload = Self._payload()
			if let session = Self._session() {
				payload["session"] = session
			} else if let waiting = Self._readKeychain(Self._waitingAccount) {
				self._lastCheck = Date()
				self._send(waiting, transfer: false, again: true, completion: completion)
				return
			} else if case .locked = self.state {
				// Locked before it was ever activated: asked without a session, so the lock goes once the site
				// no longer blocks this certificate (the code screen comes next).
			} else {
				self.state = .needsActivation
				completion?()
				return
			}
			self._lastCheck = Date()
			self._post("check", payload) { json, refused in
				self._handle(json, newSession: nil, refused: refused)
				completion?()
			}
		}
	}

	/// The background refresh: checks now and waits for the answer.
	func checkNow() async {
		await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
			check(force: true) { continuation.resume() }
		}
	}

	/// Sends the code typed by the customer. With `transfer`, a code that is on another device moves here
	/// (the site allows it once every 30 days).
	func activate(code: String, transfer: Bool = false) {
		let typed = code.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !typed.isEmpty else { return }
		DispatchQueue.main.async {
			guard !self.isBusy else { return }
			self.activationError = nil
			self.canTransfer = false
			self._send(typed, transfer: transfer, again: false)
		}
	}

	/// Leaves the waiting screen to type another code.
	func forgetWaitingCode() {
		Self._deleteKeychain(Self._waitingAccount)
		code = ""
		activationError = nil
		if state == .waitingApproval { state = .needsActivation }
	}

	/// `again`: a code that waits for the owner's approval, sent by itself. Without an answer it goes on waiting.
	/// Main queue only.
	private func _send(_ typed: String, transfer: Bool, again: Bool, completion: (() -> Void)? = nil) {
		var payload = Self._payload()
		payload["code"] = typed
		if transfer { payload["transfer"] = true }
		if again { payload["again"] = true }
		_post("activate", payload) { json, refused in
			defer { completion?() }
			guard let json else {
				if !again {
					self.activationError = refused
						? Self._refusedMessage
						: "ما قدرنا نوصل للسيرفر. تأكد من الإنترنت وحاول مرة ثانية."
				}
				return
			}
			let status = json["status"] as? String
			if status == "allowed", let session = json["session"] as? String, !session.isEmpty {
				self._handle(json, newSession: session)
			} else if status == "blocked" || status == "pending" {
				if status == "pending" { Self._writeKeychain(Self._waitingAccount, typed) }
				self._handle(json, newSession: nil)
			} else if again, status == "too_many" {
				// Wrong codes typed by others on the same network (many phones share one address): goes on waiting.
			} else {
				// Wrong, ended or on another device: back to the code screen, with the reason.
				Self._deleteKeychain(Self._waitingAccount)
				UserDefaults.standard.removeObject(forKey: Self._lockedKey)
				self.state = .needsActivation
				self.canTransfer = status == "in_use" && json["canTransfer"] as? Bool == true
				self.activationError = json["message"] as? String ?? "الكود غير صحيح."
			}
		}
	}

	/// `done(answer, refused)`: the signed answer, or nil with `refused` when an answer came that the site
	/// didn't sign (or that answers another request).
	private func _post(_ path: String, _ payload: [String: Any], done: @escaping ([String: Any]?, Bool) -> Void) {
		let nonce = OfuqSignature.nonce()
		let installId = Self._installId()
		var payload = payload
		payload["nonce"] = nonce
		payload["installId"] = installId
		guard
			let url = URL(string: "\(Ofuq.api)/\(path)"),
			let body = try? JSONSerialization.data(withJSONObject: payload)
		else {
			done(nil, false)
			return
		}
		isBusy = true
		var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
		request.httpMethod = "POST"
		request.setValue("application/json", forHTTPHeaderField: "Content-Type")
		request.setValue("application/json", forHTTPHeaderField: "Accept")
		request.httpBody = body

		URLSession.shared.dataTask(with: request) { data, response, _ in
			var json: [String: Any]?
			var refused = false
			if (response as? HTTPURLResponse)?.statusCode == 200, let data {
				// Only the signed copy counts (see OfuqSignature).
				json = OfuqSignature.answer(data, nonce: nonce, installId: installId)
				refused = json == nil
			}
			DispatchQueue.main.async {
				self.isBusy = false
				done(json, refused)
			}
		}.resume()
	}

	/// Main queue only. `refused`: an answer came that the site didn't sign.
	private func _handle(_ json: [String: Any]?, newSession: String?, refused: Bool = false) {
		let defaults = UserDefaults.standard
		if let contact = json?["contact"] as? String, URL(string: contact)?.scheme == "https" {
			defaults.set(contact, forKey: Self._contactKey)
			self.contact = contact
		}

		guard let json, let status = json["status"] as? String else {
			// No answer (no internet, site down, or an answer the site didn't sign): nothing changes while
			// the grace period lasts.
			if state == .checking || (state == .allowed && !Self._withinGrace()) {
				state = .locked(refused ? Self._refusedMessage : Self._offlineMessage)
			}
			return
		}

		let message = json["message"] as? String ?? "هذه النسخة من أفق موقوفة. راجع الإدارة."
		switch status {
		case "allowed":
			if let newSession { Self._writeKeychain(Self._sessionAccount, newSession) }
			Self._deleteKeychain(Self._waitingAccount)
			code = ""
			defaults.set(Date().timeIntervalSince1970, forKey: Self._lastOkKey)
			defaults.removeObject(forKey: Self._lockedKey)
			defaults.removeObject(forKey: Self._movedKey)
			movedNotice = nil
			canTransfer = false
			OfuqMessages.shared.update(json["messages"])
			if let name = json["name"] as? String {
				customerName = name
				defaults.set(name, forKey: Self._nameKey)
			}
			if let ms = json["expires"] as? Double, ms > 0 {
				let fresh = Date(timeIntervalSince1970: ms / 1000)
				let changed = fresh != expires
				expires = fresh
				defaults.set(ms, forKey: Self._expiresKey)
				if changed || state != .allowed {
					_scheduleReminders()
				}
			}
			let wasAllowed = state == .allowed
			state = .allowed
			activationError = nil
			if !wasAllowed || newSession != nil {
				_reloadStore()
			}
		case "needs_activation":
			// The code was cancelled, released or moved to another device: the old session is useless.
			Self._deleteKeychain(Self._sessionAccount)
			defaults.removeObject(forKey: Self._lastOkKey)
			defaults.removeObject(forKey: Self._lockedKey)
			if json["moved"] as? Bool == true {
				movedNotice = message
				defaults.set(message, forKey: Self._movedKey)
			}
			state = .needsActivation
		case "pending":
			_waitForApproval()
		case "blocked" where json["pending"] as? Bool == true:
			// Activated before the owner had to approve this certificate: the session stays, and opens Ofuq then.
			_waitForApproval()
		case "expired", "blocked":
			defaults.removeObject(forKey: Self._lastOkKey)
			if status == "expired" {
				// The owner's messages to this receipt (a renewal offer) show on the lock screen.
				OfuqMessages.shared.update(json["messages"])
			}
			if status == "blocked" {
				// Stays locked offline until the site says otherwise.
				defaults.set(message, forKey: Self._lockedKey)
			}
			state = .locked(message)
		default:
			break
		}
	}

	private func _waitForApproval() {
		let defaults = UserDefaults.standard
		defaults.removeObject(forKey: Self._lastOkKey)
		defaults.removeObject(forKey: Self._lockedKey)
		activationError = nil
		state = .waitingApproval
	}

	/// The store's lists are read again with the new session.
	private func _reloadStore() {
		RemoteSources.sync()
		Task { @MainActor in
			await StoreBanners.shared.refresh(force: true)
			await StoreBanners.cards.refresh(force: true)
		}
	}

	private static func _withinGrace() -> Bool {
		let last = UserDefaults.standard.double(forKey: _lastOkKey)
		guard last > 0 else { return false }
		let age = Date().timeIntervalSince1970 - last
		return age >= 0 && age < _offlineGrace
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

	// MARK: - Keychain (this device only; the install id stays the same after reinstalling)

	private static func _session() -> String? {
		_readKeychain(_sessionAccount)
	}

	private static func _installId() -> String {
		if let existing = _readKeychain(_installAccount) { return existing }
		let fresh = UUID().uuidString
		_writeKeychain(_installAccount, fresh)
		return _readKeychain(_installAccount) ?? fresh
	}

	private static func _baseQuery(_ account: String) -> [String: Any] {
		[
			kSecClass as String: kSecClassGenericPassword,
			kSecAttrService as String: _keychainService,
			kSecAttrAccount as String: account,
		]
	}

	private static func _readKeychain(_ account: String) -> String? {
		var query = _baseQuery(account)
		query[kSecReturnData as String] = true
		query[kSecMatchLimit as String] = kSecMatchLimitOne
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

	private static func _writeKeychain(_ account: String, _ value: String) {
		_deleteKeychain(account)
		var query = _baseQuery(account)
		query[kSecValueData as String] = Data(value.utf8)
		query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
		SecItemAdd(query as CFDictionary, nil)
	}

	private static func _deleteKeychain(_ account: String) {
		SecItemDelete(_baseQuery(account) as CFDictionary)
	}
}
