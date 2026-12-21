//
//  NetworkWatcher.swift
//  Ofuq
//
//  Follows the network, so downloads wait for it instead of failing: a download that lost the network
//  continues by itself when it comes back, and "Download on Wi-Fi Only" waits for a network that is not
//  mobile data or a personal hotspot.
//

import Foundation
import Network

final class NetworkWatcher {
	static let shared = NetworkWatcher()

	/// Settings > Downloads > "Download on Wi-Fi Only". Off by default.
	static let wifiOnlyKey = "ofuq.downloads.wifiOnly"

	static var wifiOnly: Bool {
		UserDefaults.standard.bool(forKey: wifiOnlyKey)
	}

	/// Main queue only.
	private(set) var isConnected = true
	/// Not mobile data, not a personal hotspot. Main queue only.
	private(set) var isUnmetered = true
	/// Called on the main queue when the network changes.
	var onChange: (() -> Void)?

	private let _monitor = NWPathMonitor()
	private var _started = false

	private init() {}

	/// Main queue only.
	func start() {
		guard !_started else { return }
		_started = true
		_monitor.pathUpdateHandler = { [weak self] path in
			let connected = path.status == .satisfied
			let unmetered = !path.isExpensive
			DispatchQueue.main.async {
				guard let self else { return }
				let changed = connected != self.isConnected || unmetered != self.isUnmetered
				self.isConnected = connected
				self.isUnmetered = unmetered
				if changed {
					self.onChange?()
				}
			}
		}
		_monitor.start(queue: DispatchQueue(label: "ofuq.networkWatcher", qos: .utility))
	}

	/// Whether downloads may run now. Main queue only.
	var allowsDownloads: Bool {
		isConnected && (!Self.wifiOnly || isUnmetered)
	}
}
