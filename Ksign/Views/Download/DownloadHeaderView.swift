//
//  DownloadHeaderView.swift
//  Feather
//
//  Created by samara on 16.05.2025.
//

import SwiftUI
import Combine

struct DownloadHeaderView: View {
	@ObservedObject var downloadManager: DownloadManager
	
	var body: some View {
		ZStack {
			if !downloadManager.manualDownloads.isEmpty {
				VStack {
					VStack(spacing: 12) {
						if let firstDownload = downloadManager.manualDownloads.first {
							DownloadItemView(download: firstDownload)
							
							if downloadManager.manualDownloads.count > 1 {
								HStack {
									Spacer()
									Text(verbatim: "+\(downloadManager.manualDownloads.count - 1)")
										.font(.caption)
										.foregroundColor(.secondary)
										.padding(.vertical, 4)
								}
							}
						}
					}
					.padding(.horizontal)
				}
				.transition(.move(edge: .top).combined(with: .opacity))
			}
		}
		.animation(.spring(), value: downloadManager.manualDownloads.count)
	}
}

struct DownloadItemView: View {
	@ObservedObject var download: Download

	var body: some View {
		HStack(spacing: 12) {
			VStack(alignment: .leading, spacing: 4) {
				Text(download.fileName)
					.font(.subheadline)
					.lineLimit(1)

				ProgressView(value: min(max(download.overallProgress, 0), 1))
					.progressViewStyle(.linear)

				HStack {
					Text(verbatim: "\(Int(download.overallProgress * 100))%")
						.contentTransition(.numericText())
					// Ofuq: what was downloaded is kept; it continues by itself, or with a tap when paused.
					if download.isQueued {
						Label(String.localized("In queue"), systemImage: "clock")
							.lineLimit(1)
					} else if download.isPaused {
						Label(String.localized("Paused"), systemImage: "pause.fill")
							.lineLimit(1)
					} else if download.isWaitingForNetwork {
						Label(String.localized("Waiting for connection…"), systemImage: "wifi.slash")
							.lineLimit(1)
					}
					Spacer()
					if download.totalBytes > 0 {
						Text(verbatim: "\(download.bytesDownloaded.formattedByteCount) / \(download.totalBytes.formattedByteCount)")
							.contentTransition(.numericText())
					}
				}
				.font(.caption)
				.foregroundColor(.secondary)

				// Ofuq: how fast, and how long is left.
				if
					!download.isPaused,
					!download.isQueued,
					!download.isWaitingForNetwork,
					download.unpackageProgress == 0,
					let speed = download.speedText
				{
					Text(verbatim: speed)
						.font(.caption)
						.foregroundColor(.secondary)
						.monospacedDigit()
						.lineLimit(1)
				}
			}

			// Ofuq: pause (what was received is kept) or continue.
			if download.isPaused || download.canPause {
				Button {
					DownloadControls.tap(download)
				} label: {
					Image(systemName: download.isPaused ? "play.circle.fill" : "pause.circle.fill")
						.font(.title2)
						.foregroundStyle(.tint)
				}
				.buttonStyle(.borderless)
				.accessibilityLabel(DownloadControls.accessibilityLabel(for: download))
			}
		}
		.padding(.vertical, 4)
		.contentShape(Rectangle())
		.contextMenu {
			DownloadMenuItems(download: download)
		}
	}
}
