//
//  DownloadControls.swift
//  Ofuq
//
//  What a tap on the circle of a download does, the same in the store, the sources and the Library: it pauses
//  the download (what was received is kept) or continues it. Cancel Download is in its menu (long press).
//  A download that can't be paused (its server does not send parts) asks before it is cancelled, since
//  cancelling it loses what was received.
//

import SwiftUI

enum DownloadControls {
	/// A tap on the circle of `download`.
	static func tap(_ download: Download) {
		let manager = DownloadManager.shared
		guard manager.getDownload(by: download.id) === download else { return }

		if download.isPaused || download.canPause {
			UIImpactFeedbackGenerator(style: .light).impactOccurred()
			manager.togglePause(download)
			return
		}
		if canCancel(download) {
			confirmCancel(download)
		}
	}

	/// Whether the download can still be cancelled (not once it is being imported).
	static func canCancel(_ download: Download) -> Bool {
		!download.onlyArchiving && !download.isDownloaded && download.unpackageProgress == 0
	}

	/// Asks before cancelling a download that can't be paused.
	static func confirmCancel(_ download: Download) {
		guard UIApplication.topViewController() != nil else { return }
		UIAlertController.showAlert(
			title: .localized("Cancel Download"),
			message: .localized("This server does not allow pausing, so cancelling loses what was downloaded."),
			actions: [
				UIAlertAction(title: .localized("Cancel Download"), style: .destructive) { _ in
					DownloadManager.shared.cancelDownload(download)
				},
				UIAlertAction(title: .localized("Continue"), style: .cancel)
			]
		)
	}

	/// The symbol in the circle: what a tap does, or what the download waits for.
	static func symbol(for download: Download) -> String {
		if download.unpackageProgress > 0 || download.isDownloaded {
			return "archivebox.fill"
		}
		if download.isPaused {
			return "play.fill"
		}
		if download.isQueued {
			return "clock"
		}
		if download.isWaitingForNetwork {
			return "wifi.slash"
		}
		return download.canPause ? "pause.fill" : "stop.fill"
	}

	/// What VoiceOver says for the circle.
	static func accessibilityLabel(for download: Download) -> String {
		if download.isPaused {
			return .localized("Resume")
		}
		if download.canPause {
			return .localized("Pause")
		}
		return .localized("Cancel Download")
	}
}

/// The menu of a download (long press on its circle or its row): Pause or Resume, and Cancel Download.
/// The view that shows the menu observes the download, so the menu is built from its current state.
struct DownloadMenuItems: View {
	let download: Download

	var body: some View {
		if download.isPaused {
			Button {
				DownloadManager.shared.resumeDownload(download)
			} label: {
				Label(String.localized("Resume"), systemImage: "play.fill")
			}
		} else if download.canPause {
			Button {
				DownloadManager.shared.pauseDownload(download)
			} label: {
				Label(String.localized("Pause"), systemImage: "pause.fill")
			}
		}
		if DownloadControls.canCancel(download) {
			Button(role: .destructive) {
				DownloadManager.shared.cancelDownload(download)
			} label: {
				Label(String.localized("Cancel Download"), systemImage: "xmark")
			}
		}
	}
}

/// One line on what a download is doing: "45% • 2.4 MB/s • 3 min left", "Paused • 45%", "In queue"…
struct DownloadStatusText: View {
	@ObservedObject var download: Download

	var body: some View {
		Text(verbatim: download.statusText)
			.monospacedDigit()
	}
}
