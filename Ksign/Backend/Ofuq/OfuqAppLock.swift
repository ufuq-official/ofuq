//
//  OfuqAppLock.swift
//  Ofuq
//
//  "Lock Ofuq with Face ID" (Settings > App Features): when it is on, Ofuq locks every time it goes to the
//  background and opens again with Face ID, Touch ID or the iPhone's passcode. Turning it on asks for Face ID
//  first, so nobody locks Ofuq with a face that doesn't open it. Without any passcode on the iPhone there is
//  nothing to check, so Ofuq doesn't stay locked.
//

import Foundation
import LocalAuthentication

final class OfuqAppLock: ObservableObject {
	static let shared = OfuqAppLock()

	private static let _key = "ofuq.appLock"

	@Published private(set) var isEnabled: Bool
	@Published private(set) var isLocked: Bool
	@Published private(set) var isAuthenticating = false
	@Published private(set) var errorText: String?

	/// Face ID is asked by itself once per lock; after a cancel the button asks again.
	private var _askedThisTime = false

	private init() {
		let on = UserDefaults.standard.bool(forKey: Self._key)
		isEnabled = on
		isLocked = on
	}

	/// What opens the lock on this iPhone.
	var methodName: String {
		let context = LAContext()
		_ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
		switch context.biometryType {
		case .faceID:  return "Face ID"
		case .touchID: return "Touch ID"
		default:       return .localized("Passcode")
		}
	}

	var methodSymbol: String {
		let context = LAContext()
		_ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
		switch context.biometryType {
		case .faceID:  return "faceid"
		case .touchID: return "touchid"
		default:       return "lock.fill"
		}
	}

	func setEnabled(_ on: Bool) {
		errorText = nil
		guard on else {
			isEnabled = false
			UserDefaults.standard.set(false, forKey: Self._key)
			return
		}
		_authenticate(reason: .localized("Turn on the Ofuq lock")) { ok in
			guard ok else { return }
			self.isEnabled = true
			UserDefaults.standard.set(true, forKey: Self._key)
		}
	}

	/// Ofuq went to the background.
	func lockIfEnabled() {
		guard isEnabled else { return }
		isLocked = true
		_askedThisTime = false
	}

	/// Ofuq came to the front: asks by itself once.
	func unlockAutomatically() {
		guard isLocked, !_askedThisTime else { return }
		unlock()
	}

	func unlock() {
		guard isLocked, !isAuthenticating else { return }
		_askedThisTime = true
		guard LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
			// No passcode on the iPhone any more: nothing can open the lock, so it doesn't hold.
			isLocked = false
			return
		}
		_authenticate(reason: .localized("Open Ofuq")) { ok in
			if ok { self.isLocked = false }
		}
	}

	private func _authenticate(reason: String, done: @escaping (Bool) -> Void) {
		let context = LAContext()
		var error: NSError?
		guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
			errorText = .localized("Set a passcode or Face ID on this iPhone first.")
			done(false)
			return
		}
		isAuthenticating = true
		context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
			DispatchQueue.main.async {
				self.isAuthenticating = false
				done(ok)
			}
		}
	}
}
