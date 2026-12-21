//
//  StoreRequestView.swift
//  Ofuq
//
//  "Request an App" (see OfuqRequests): opened from the account menu, or from a search that found nothing
//  (then the name is already filled in).
//

import SwiftUI

struct StoreRequestView: View {
	@Environment(\.dismiss) private var _dismiss
	@State private var _name = OfuqRequests.takeDraft()
	@State private var _note = ""
	@State private var _sending = false
	@State private var _result: OfuqRequests.Result?
	@FocusState private var _nameFocused: Bool

	private var _trimmedName: String {
		_name.trimmingCharacters(in: .whitespacesAndNewlines)
	}

	private var _isDone: Bool {
		_result == .sent || _result == .already
	}

	var body: some View {
		NavigationStack {
			Form {
				Section {
					TextField(String.localized("App Name"), text: $_name)
						.focused($_nameFocused)
						.submitLabel(.next)
						.disabled(_isDone)
					TextField(String.localized("Note (optional), like the version you want"), text: $_note, axis: .vertical)
						.lineLimit(2...4)
						.disabled(_isDone)
				} footer: {
					Text(String.localized("Didn't find an app? Ask for it. When it's added you get a message in Ofuq."))
				}

				if let _result {
					Section {
						Label(_resultText(_result), systemImage: _isDone ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
							.foregroundStyle(_isDone ? Color.green : Color.orange)
					}
				}

				Section {
					Button {
						Task { await _send() }
					} label: {
						HStack {
							Spacer()
							if _sending {
								ProgressView()
							} else {
								Text(String.localized(_isDone ? "Done" : "Send Request"))
									.font(.headline)
							}
							Spacer()
						}
					}
					.disabled(_sending || (!_isDone && _trimmedName.count < 2))
				}
			}
			.navigationTitle(String.localized("Request an App"))
			.navigationBarTitleDisplayMode(.inline)
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button(String.localized("Close")) { _dismiss() }
				}
			}
			.onAppear {
				if _name.isEmpty { _nameFocused = true }
			}
		}
	}

	private func _send() async {
		if _isDone {
			_dismiss()
			return
		}
		_sending = true
		let result = await OfuqRequests.send(name: _trimmedName, note: _note.trimmingCharacters(in: .whitespacesAndNewlines))
		_sending = false
		_result = result
	}

	private func _resultText(_ result: OfuqRequests.Result) -> String {
		switch result {
		case .sent:
			return .localized("Request sent. You get a message in Ofuq when it's added.")
		case .already:
			return .localized("You already asked for this app. You get a message when it's added.")
		case .tooMany(let message):
			return message.isEmpty ? .localized("You asked for many apps today. Try again tomorrow.") : message
		case .failed:
			return .localized("The request wasn't sent. Check the internet and try again.")
		}
	}
}
