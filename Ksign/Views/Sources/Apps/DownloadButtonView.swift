//
//  DownloadButtonView.swift
//  Feather
//
//  Created by samsam on 7/25/25.
//

import SwiftUI
import AltSourceKit
import NimbleViews

struct DownloadButtonView: View {
	let app: ASRepository.App
	@ObservedObject private var downloadManager = DownloadManager.shared
	@ObservedObject private var _installer = StoreInstaller.shared

	var body: some View {
		ZStack {
			if let currentDownload = downloadManager.getDownload(by: app.currentUniqueId) {
				// Ofuq: a tap pauses or continues the download; Cancel Download is in its menu.
				_DownloadRing(download: currentDownload)
					.compatTransition()
			} else if _installer.phase(for: app) == .signing {
				// Downloaded, now being signed for the install.
				ProgressView()
					.frame(width: 31, height: 31)
					.compatTransition()
			} else {
				Button {
					// Ofuq: like Install in the store, the app is downloaded, signed with the selected
					// certificate and installed. Without a certificate it is only downloaded, as before.
					if StoreInstaller.selectedCertificate() != nil {
						_installer.install(app)
					} else if let url = app.currentDownloadUrl {
						_ = downloadManager.startDownload(from: url, id: app.currentUniqueId)
					}
				} label: {
					Text(.localized("Get"))
						.lineLimit(0)
						.font(.headline.bold())
						.foregroundStyle(Color.accentColor)
						.padding(.horizontal, 24)
						.padding(.vertical, 6)
						.background(Color(uiColor: .quaternarySystemFill))
						.clipShape(Capsule())
				}
				.buttonStyle(.borderless)
				.compatTransition()
			}
		}
		.animation(.easeInOut(duration: 0.3), value: downloadManager.getDownload(by: app.currentUniqueId) != nil)
	}
}

/// Ofuq: the circle of a download in the sources: its progress, and what a tap does (pause, continue).
private struct _DownloadRing: View {
	@ObservedObject var download: Download

	var body: some View {
		ZStack {
			Circle()
				.trim(from: 0, to: download.overallProgress)
				.stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.3, lineCap: .round))
				.rotationEffect(.degrees(-90))
				.frame(width: 31, height: 31)
				.animation(.smooth, value: download.overallProgress)

			Image(systemName: DownloadControls.symbol(for: download))
				.foregroundStyle(.tint)
				.font(.footnote).bold()
		}
		.frame(width: 31, height: 31)
		.contentShape(Circle())
		.onTapGesture {
			DownloadControls.tap(download)
		}
		.contextMenu {
			DownloadMenuItems(download: download)
		}
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(DownloadControls.accessibilityLabel(for: download))
		.accessibilityValue(download.statusText)
		.accessibilityAddTraits(.isButton)
	}
}
