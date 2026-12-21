//
//  OfuqAppLockView.swift
//  Ofuq
//
//  Covers Ofuq while the Face ID lock is closed (see OfuqAppLock), and in the app switcher.
//

import SwiftUI

struct OfuqAppLockView: View {
	@ObservedObject var lock: OfuqAppLock

	var body: some View {
		ZStack {
			Rectangle()
				.fill(.ultraThinMaterial)
				.ignoresSafeArea()
			Color.black.opacity(0.55)
				.ignoresSafeArea()

			VStack(spacing: 20) {
				Image("LaunchLogo")
					.resizable()
					.scaledToFit()
					.frame(width: 88, height: 88)
					.clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
					.accessibilityHidden(true)

				Text(String.localized("Ofuq Is Locked"))
					.font(.title2.bold())
					.foregroundStyle(.white)

				// Only a cover while Ofuq is in the app switcher: nothing to open then.
				if lock.isLocked {
					Button {
						lock.unlock()
					} label: {
						Group {
							if lock.isAuthenticating {
								ProgressView().tint(.white)
							} else {
								Label(String.localized("Open with %@", arguments: lock.methodName), systemImage: lock.methodSymbol)
									.font(.headline)
							}
						}
						.frame(maxWidth: 260)
						.padding(.vertical, 10)
					}
					.buttonStyle(.borderedProminent)
					.disabled(lock.isAuthenticating)
				}
			}
			.padding(32)
		}
	}
}
