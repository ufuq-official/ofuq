//
//  NetworkMonitor.swift
//  Ofuq
//
//  Whether iOS has a network right now, so downloads waiting for it continue as soon as it comes back
//  (see DownloadManager).
//

import Foundation
import Network

final class NetworkMonitor {
	static let shared = NetworkMonitor()

	/// Read on the main queue.
	private(set) var isOnline = true
	/// Called on the main queue at every network change (Wi-Fi to cellular too), with whether there is one.
	var onChange: ((Bool) -> Void)?

	private let _monitor = NWPathMonitor()

	private init() {
		_monitor.pathUpdateHandler = { [weak self] path in
			let online = path.status == .satisfied
			DispatchQueue.main.async {
				guard let self else { return }
				self.isOnline = online
				self.onChange?(online)
			}
		}
		_monitor.start(queue: DispatchQueue(label: "ofuq.network-monitor", qos: .utility))
	}
}
