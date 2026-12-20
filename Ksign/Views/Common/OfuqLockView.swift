//
//  OfuqLockView.swift
//  Ofuq
//
//  The screen a blocked copy of Ofuq shows over everything (see OfuqLicense).
//

import SwiftUI

struct OfuqLockView: View {
	@ObservedObject var license: OfuqLicense
	let message: String
	@State private var copied = false

	var body: some View {
		ZStack {
			Color.black.ignoresSafeArea()

			VStack(spacing: 18) {
				Image(systemName: "lock.shield.fill")
					.font(.system(size: 64))
					.foregroundStyle(.orange)

				Text("أفق مقفول")
					.font(.title.bold())
					.foregroundStyle(.white)

				Text(message)
					.font(.body)
					.multilineTextAlignment(.center)
					.foregroundStyle(.white.opacity(0.85))
					.padding(.horizontal, 28)

				Button {
					UIApplication.open(license.contact)
				} label: {
					Label("تواصل معنا", systemImage: "paperplane.fill")
						.font(.headline)
						.frame(maxWidth: 260)
						.padding(.vertical, 12)
				}
				.buttonStyle(.borderedProminent)

				Button {
					license.check(force: true)
				} label: {
					if license.isChecking {
						ProgressView()
					} else {
						Text("تحقق مرة ثانية")
					}
				}
				.foregroundStyle(.white)
				.disabled(license.isChecking)

				Button {
					UIPasteboard.general.string = license.installId
					copied = true
				} label: {
					VStack(spacing: 4) {
						Text(copied ? "تم نسخ رمز الجهاز" : "رمز الجهاز (اضغط للنسخ)")
							.font(.caption)
						Text(license.installId)
							.font(.caption2.monospaced())
					}
					.foregroundStyle(.white.opacity(0.6))
				}
				.padding(.top, 12)
			}
			.environment(\.layoutDirection, .rightToLeft)
		}
	}
}
