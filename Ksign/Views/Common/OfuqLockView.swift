//
//  OfuqLockView.swift
//  Ofuq
//
//  Covers the whole app until OfuqLicense allows it: the activation code screen the first time,
//  a short wait while the first check runs, the waiting screen while the owner still has to approve
//  this copy's certificate, or the lock screen with the site's message.
//

import SwiftUI

struct OfuqLockView: View {
	@ObservedObject var license: OfuqLicense
	@ObservedObject private var messages = OfuqMessages.shared
	@State private var copied = false
	@State private var confirmTransfer = false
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
					case .waitingApproval:
						_waiting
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

			// The subscription was moved to another device: this one says so, in case the subscriber didn't.
			if let moved = license.movedNotice {
				Label(moved, systemImage: "iphone.and.arrow.forward")
					.font(.footnote.bold())
					.multilineTextAlignment(.leading)
					.foregroundStyle(.orange)
					.padding(12)
					.background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
			}

			TextField("XXXXX-XXXXX", text: $license.code)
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
				.onSubmit { license.activate(code: license.code) }

			if let error = license.activationError {
				Text(error)
					.font(.footnote.bold())
					.multilineTextAlignment(.center)
					.foregroundStyle(license.canTransfer ? Color.orange : Color.red)
			}

			// A new iPhone: the code is still on the old one and can be moved here.
			if license.canTransfer {
				Button {
					codeFocused = false
					confirmTransfer = true
				} label: {
					Label("نقل الكود لهذا الجهاز", systemImage: "arrow.left.arrow.right")
						.font(.headline)
						.frame(maxWidth: 260)
						.padding(.vertical, 12)
				}
				.buttonStyle(.bordered)
				.tint(.orange)
				.disabled(license.isBusy)
				.confirmationDialog("نقل الكود لهذا الجهاز؟", isPresented: $confirmTransfer, titleVisibility: .visible) {
					Button("نقل الكود") {
						license.activate(code: license.code, transfer: true)
					}
					Button("إلغاء", role: .cancel) {}
				} message: {
					Text("أفق ينقفل على الجهاز القديم. تقدر تنقل الكود مرة وحدة كل 30 يوم.")
				}
			}

			Button {
				codeFocused = false
				license.activate(code: license.code)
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
			.disabled(license.isBusy || license.code.trimmingCharacters(in: .whitespaces).isEmpty)

			_contactButton("ما عندك كود؟ تواصل معنا")
			_installCode
		}
	}

	// MARK: Waiting for the owner's approval

	private var _waiting: some View {
		VStack(spacing: 18) {
			Image(systemName: "hourglass")
				.font(.system(size: 56))
				.foregroundStyle(.orange)

			Text("بانتظار موافقة الإدارة")
				.font(.title.bold())
				.foregroundStyle(.white)

			Text("كودك صحيح. أول ما توافق الإدارة على شهادتك ينفتح أفق وحده، وما تحتاج تكتب الكود مرة ثانية ولا تحذف التطبيق.")
				.multilineTextAlignment(.center)
				.foregroundStyle(.white.opacity(0.85))

			ProgressView()
				.tint(.white)

			_contactButton("راجع الإدارة")

			Button("تحقق هسه") {
				license.check(force: true)
			}
			.foregroundStyle(.white)
			.disabled(license.isBusy)

			// Empty for a device activated before: its session waits, not a code.
			if !license.code.isEmpty {
				Button("كتابة كود ثاني") {
					license.forgetWaitingCode()
				}
				.font(.footnote)
				.foregroundStyle(.white.opacity(0.7))
				.disabled(license.isBusy)
			}

			_installCode
		}
		// Asks again while this screen is up: Ofuq opens a few seconds after the approval.
		.task {
			while !Task.isCancelled {
				try? await Task.sleep(nanoseconds: 20_000_000_000)
				guard !Task.isCancelled else { return }
				license.check(force: true)
			}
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

			// A message from the owner to this receipt (a renewal offer, say).
			if let latest = messages.items.first {
				VStack(alignment: .leading, spacing: 6) {
					Label(latest.title, systemImage: "envelope.fill")
						.font(.subheadline.bold())
						.foregroundStyle(.white)
					if !latest.body.isEmpty {
						Text(latest.body)
							.font(.footnote)
							.foregroundStyle(.white.opacity(0.8))
					}
					if let url = latest.url {
						Link(destination: url) {
							Text("فتح الرابط")
								.font(.footnote.bold())
								.foregroundStyle(.orange)
						}
					}
				}
				.frame(maxWidth: .infinity, alignment: .leading)
				.padding(14)
				.background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
			}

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
