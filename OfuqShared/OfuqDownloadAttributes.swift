//
//  OfuqDownloadAttributes.swift
//  Ofuq
//
//  The Live Activity of downloads (Lock Screen and Dynamic Island, iOS 16.1 to 18; iOS 26 shows the system's
//  own progress card instead). Built into both the app, which starts and updates it, and the
//  OfuqLiveActivity widget extension, which draws it.
//

import Foundation

#if canImport(ActivityKit)
import ActivityKit

@available(iOS 16.1, *)
struct OfuqDownloadAttributes: ActivityAttributes {
	struct ContentState: Codable, Hashable {
		enum Phase: String, Codable, Hashable {
			case downloading
			case waiting
			case paused
			case background
			case verifying
			case done
			case failed
		}

		/// The app's name.
		var title: String
		/// 0...1 of the download.
		var progress: Double
		/// "120 MB / 300 MB • 5 MB/s", "Waiting for Wi-Fi", ... (already in the user's language).
		var detail: String
		var phase: Phase
		/// Other downloads in the queue.
		var others: Int
	}

	/// When the first download of this activity started.
	var startedAt: Date
}
#endif
