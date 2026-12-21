//
//  VersionHistoryView.swift
//  Feather
//
//  Created by Nagata Asami on 27/7/25.
//

import SwiftUI
import AltSourceKit

// MARK: - VersionHistoryView
struct VersionHistoryView: View {
	@Environment(\.dismiss) var dismiss
	
    let app: ASRepository.App
    let versions: [ASRepository.App.Version]
    /// Ofuq: false for the sources Ofuq manages, whose download links stay private.
    var canCopyLinks = true
    
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(versions.indices, id: \.self) { index in
                    let version = versions[index]
                    AppVersionInfo(
                        version: version.version,
                        date: version.date?.date,
                        description: version.localizedDescription ?? .localized("No release notes available")
                    )
                    .padding(.horizontal)
                    .background(Color(.systemBackground))
                    .contextMenu {
                        if let downloadURL = version.downloadURL {
                            Button {
                                _ = DownloadManager.shared.startDownload(
                                    from: downloadURL,
                                    id: app.currentUniqueId
                                )
								dismiss()
                            } label: {
                                Label(version.version, systemImage: "arrow.down")
                            }
                            
                            if canCopyLinks {
                                Button {
                                    UIPasteboard.general.string = downloadURL.absoluteString
                                } label: {
                                    Label(.localized("Copy Download URL"), systemImage: "doc.on.clipboard")
                                }
                            }
                        }
                    }
                    
                    Divider().padding(.horizontal)
                }
            }
            .padding(.top, 8)
        }
    }
}

