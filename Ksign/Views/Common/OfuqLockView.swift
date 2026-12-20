//
//  OfuqLockView.swift
//  Ofuq
//
//  Covers the whole app until OfuqLicense allows it: the activation code screen the first time,
//  a short wait while the first check runs, or the lock screen with the site's message.
//

import SwiftUI

struct OfuqLockView: View {
	@ObservedObject var license: OfuqLicense
	@State private var code = ""
	@State private var copied = false
	@FocusState private var codeFocused: Bool

	var body: some View {
		ZStack {
			Color.black.ignoresSafeArea()

			ScrollView {
				VStack(spacing: 18) {
					switch license.state {
					case .checking, .allowed:
						ProgressView()
							.tint(.white)
							.padding(.top, 200)
					case .needsActivation:
						_activation
					case .locked(let message):
						_locked(message)
					}
				}
				.frame(maxWidth: .infinity)
				.padding(.top, 80)
				.padding(.horizontal, 28)
			}
		}
		.environment(\.layoutDirection, .rightToLeft)
	}

	// MARK: Activation code

	private var _activation: some View {
		VStack(spacing: 18) {
			Image(systemName: "key.fill")
				.font(.system(size: 56))
				.foregroundStyle(.orange)

			Text("تفعيل أفق")
				.font(.title.bold())
				.foregroundStyle(.white)

			Text("اكتب كود التفعيل الموجود في وصل الدفع مالتك.")
				.multilineTextAlignment(.center)
				.foregroundStyle(.white.opacity(0.85))

			TextField("XXXXX-XXXXX", text: $code)
				.textInputAutocapitalization(.characters)
				.autocorrectionDisabled()
				.keyboardType(.asciiCapable)
				.font(.title3.monospaced())
				.multilineTextAlignment(.center)
				.padding(.vertical, 12)
				.background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
				.foregroundStyle(.white)
				.environment(\.layoutDirection, .leftToRight)
				.focused($codeFocused)
				.submitLabel(.go)
				.onSubmit { license.activate(code: code) }

			if let error = license.activationError {
				Text(error)
					.font(.footnote.bold())
					.multilineTextAlignment(.center)
					.foregroundStyle(.red)
			}

			Button {
				codeFocused = false
				license.activate(code: code)
			} label: {
				Group {
					if license.isBusy {
						ProgressView().tint(.white)
					} else {
						Text("تفعيل").font(.headline)
					}
				}
				.frame(maxWidth: 260)
				.padding(.vertical, 12)
			}
			.buttonStyle(.borderedProminent)
			.disabled(license.isBusy || code.trimmingCharacters(in: .whitespaces).isEmpty)

			_contactButton("ما عندك كود؟ تواصل معنا")
			_installCode
		}
	}

	// MARK: Lock screen

	private func _locked(_ message: String) -> some View {
		VStack(spacing: 18) {
			Image(systemName: "lock.shield.fill")
				.font(.system(size: 64))
				.foregroundStyle(.orange)

			Text("أفق مقفول")
				.font(.title.bold())
				.foregroundStyle(.white)

			Text(message)
				.multilineTextAlignment(.center)
				.foregroundStyle(.white.opacity(0.85))

			_contactButton("راجع الإدارة")

			Button {
				license.check(force: true)
			} label: {
				if license.isBusy {
					ProgressView().tint(.white)
				} else {
					Text("تحقق مرة ثانية")
				}
			}
			.foregroundStyle(.white)
			.disabled(license.isBusy)

			_installCode
		}
	}

	private func _contactButton(_ title: String) -> some View {
		Button {
			UIApplication.open(license.contact)
		} label: {
			Label(title, systemImage: "paperplane.fill")
				.font(.subheadline.bold())
				.foregroundStyle(.orange)
		}
	}

	/// The device code the owner sees in Wasl, to find this device.
	private var _installCode: some View {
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
			.foregroundStyle(.white.opacity(0.5))
		}
		.padding(.top, 16)
	}
}
