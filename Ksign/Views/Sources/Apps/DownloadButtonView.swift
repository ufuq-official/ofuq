//
//  DownloadButtonView.swift
//  Feather
//
//  Created by samsam on 7/25/25.
//

import SwiftUI
import Combine
import AltSourceKit
import NimbleViews

struct DownloadButtonView: View {
	let app: ASRepository.App
	@ObservedObject private var downloadManager = DownloadManager.shared
	@ObservedObject private var _installer = StoreInstaller.shared

	@State private var downloadProgress: Double = 0
	@State private var isWaiting = false
	@State private var isPaused = false
	@State private var cancellable: AnyCancellable?

	var body: some View {
		ZStack {
			if let currentDownload = downloadManager.getDownload(by: app.currentUniqueId) {
				ZStack {
					Circle()
						.trim(from: 0, to: downloadProgress)
						.stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.3, lineCap: .round))
						.rotationEffect(.degrees(-90))
						.frame(width: 31, height: 31)
						.animation(.smooth, value: downloadProgress)

					Image(systemName: _symbol)
						.foregroundStyle(.tint)
						.font(.footnote).bold()
				}
				.onTapGesture {
					// Ofuq: a paused download continues from where it stopped.
					if currentDownload.isPaused {
						downloadManager.resumeDownload(currentDownload)
					} else if downloadProgress <= 0.75 {
						downloadManager.cancelDownload(currentDownload)
					}
				}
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
		.onAppear(perform: setupObserver)
		.onDisappear { cancellable?.cancel() }
		.onChange(of: downloadManager.downloads.description) { _ in
			setupObserver()
		}
		.animation(.easeInOut(duration: 0.3), value: downloadManager.getDownload(by: app.currentUniqueId) != nil)
	}

	/// Ofuq: no connection (what was downloaded is kept, it continues by itself), or paused.
	private var _symbol: String {
		if downloadProgress >= 0.75 {
			return "archivebox"
		}
		if isPaused {
			return "play.fill"
		}
		if isWaiting {
			return "wifi.slash"
		}
		return "square.fill"
	}

	private func setupObserver() {
		cancellable?.cancel()
		guard let download = downloadManager.getDownload(by: app.currentUniqueId) else {
			downloadProgress = 0
			isWaiting = false
			isPaused = false
			return
		}
		downloadProgress = download.overallProgress
		isWaiting = download.isWaitingForNetwork
		isPaused = download.isPaused

		let publisher = Publishers.CombineLatest4(
			download.$progress,
			download.$unpackageProgress,
			download.$isWaitingForNetwork,
			download.$isPaused
		)

		cancellable = publisher.sink { _, _, waiting, paused in
			downloadProgress = download.overallProgress
			isWaiting = waiting
			isPaused = paused
		}
	}
}
