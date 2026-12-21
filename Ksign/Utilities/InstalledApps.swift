//
//  InstalledApps.swift
//  Ofuq
//
//  Installing an app whose bundle ID is already on the iPhone replaces that app (or fails when the
//  installed one came from someone else, like the App Store copy). So an install from the store, an .ipa
//  shared to Ofuq, or an app signed from the Library always gets a bundle ID of its own: the original with
//  .1, .2, .3… added (com.zhiliaoapp.musically.1, com.zhiliaoapp.musically.2…), the first number no app
//  has. The original bundle ID is never kept, because many iPhones (newer iOS) do not tell Ofuq which apps
//  are installed, so a "free" original could still be the App Store copy. Only Ofuq's own bundle ID is
//  kept, so a new Ofuq .ipa updates Ofuq. A bundle ID typed in the signing options is kept when free.
//  The number is its own part after a dot, never glued to the last part. A number is never given twice.
//
//  What is on the iPhone comes from iOS (LSApplicationWorkspace) when iOS answers for other apps, and
//  always from the list of bundle IDs Ofuq sent for installation itself.
//

import Foundation
import OSLog

enum InstalledApps {
	/// Settings > Installation. On by default.
	static let settingKey = "ofuq.uniqueBundleIdentifiers"

	static var isEnabled: Bool {
		UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true
	}

	private static let _historyKey = "ofuq.installedBundleIdentifiers"
	/// Given to an app that is still being signed or installed (two installs of the same app at once).
	private static var _reserved = Set<String>()

	// MARK: Unique identifier

	/// The bundle ID an install gets, reserved so a second call never returns it again. Main queue only.
	/// - `numbered` true (the app's own bundle ID): `identifier` followed by a dot and the first free number
	///   (`com.app.1`, `com.app.2`…), never `identifier` itself. Ofuq's own bundle ID is kept as it is.
	/// - `numbered` false (a bundle ID chosen in the signing options): `identifier` when no app has it,
	///   otherwise the first free number.
	static func uniqueIdentifier(for identifier: String, numbered: Bool) -> String {
		let candidate = nextIdentifier(for: identifier, numbered: numbered)
		_reserved.insert(candidate)
		Logger.misc.info("Bundle ID for install: \(identifier) -> \(candidate)")
		return candidate
	}

	/// What `uniqueIdentifier(for:numbered:)` would return, without reserving it (the signing screen shows it
	/// before the user signs). Main queue only.
	static func nextIdentifier(for identifier: String, numbered: Bool) -> String {
		// No stray spaces or dots at the ends, so the result is always `com.app.1`, never `com.app .1`.
		let base = identifier
			.trimmingCharacters(in: .whitespacesAndNewlines)
			.trimmingCharacters(in: CharacterSet(charactersIn: "."))
		guard !base.isEmpty else { return identifier }
		// A new Ofuq .ipa must update Ofuq, not install a second copy.
		if base == Bundle.main.bundleIdentifier {
			return base
		}

		var number = numbered ? 1 : 0
		var candidate = numbered ? "\(base).1" : base
		while _isTaken(candidate) && number < 100_000 {
			number += 1
			candidate = "\(base).\(number)"
		}
		return candidate
	}

	/// Keeps a bundle ID chosen on the signing screen from being given to another install. Main queue only.
	static func reserve(_ identifier: String?) {
		guard let identifier, !identifier.isEmpty else { return }
		_reserved.insert(identifier)
	}

	/// Remembers a bundle ID sent for installation. Main queue only.
	static func didSendForInstall(_ identifier: String?) {
		guard let identifier, !identifier.isEmpty else { return }
		var history = UserDefaults.standard.stringArray(forKey: _historyKey) ?? []
		guard !history.contains(identifier) else { return }
		history.append(identifier)
		UserDefaults.standard.set(history, forKey: _historyKey)
	}

	/// Whether iOS says an app with this bundle ID is installed. Nil when iOS does not tell Ofuq about
	/// other apps (newer iOS), so nothing is known.
	static func isInstalled(_ identifier: String) -> Bool? {
		guard _systemAnswers else { return nil }
		return _systemIsInstalled(identifier)
	}

	private static func _isTaken(_ identifier: String) -> Bool {
		if _reserved.contains(identifier) {
			return true
		}
		if (UserDefaults.standard.stringArray(forKey: _historyKey) ?? []).contains(identifier) {
			return true
		}
		return _systemAnswers && _systemIsInstalled(identifier) == true
	}

	// MARK: iOS

	private typealias _IsInstalled = @convention(c) (AnyObject, Selector, NSString) -> Bool
	private static let _isInstalledSelector = NSSelectorFromString("applicationIsInstalled:")

	private static let _workspace: NSObject? = {
		guard
			let workspaceClass = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type,
			let workspace = workspaceClass.perform(NSSelectorFromString("defaultWorkspace"))?.takeUnretainedValue() as? NSObject,
			workspace.responds(to: _isInstalledSelector)
		else {
			return nil
		}
		return workspace
	}()

	/// Whether iOS tells Ofuq about other apps: Ofuq itself and Settings must be found, a made-up ID not.
	/// When it does not, only the list of apps Ofuq installed is used.
	private static let _systemAnswers: Bool = {
		guard
			let own = Bundle.main.bundleIdentifier,
			_systemIsInstalled(own) == true,
			_systemIsInstalled("com.apple.Preferences") == true,
			_systemIsInstalled("ofuq.check.\(UUID().uuidString.lowercased())") == false
		else {
			Logger.misc.info("iOS does not report installed apps; using the apps Ofuq installed")
			return false
		}
		return true
	}()

	private static func _systemIsInstalled(_ identifier: String) -> Bool? {
		guard let workspace = _workspace else { return nil }
		// The method returns a BOOL, not an object, so it is called through its implementation.
		let implementation = workspace.method(for: _isInstalledSelector)
		let isInstalled = unsafeBitCast(implementation, to: _IsInstalled.self)
		return isInstalled(workspace, _isInstalledSelector, identifier as NSString)
	}
}
