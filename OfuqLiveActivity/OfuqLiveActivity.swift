//
//  OfuqLiveActivity.swift
//  OfuqLiveActivity
//
//  Draws the download Live Activity: on the Lock Screen, and in the Dynamic Island (compact, minimal and
//  expanded). The app sends the text already in the user's language (see OfuqDownloadActivity).
//

import WidgetKit
import SwiftUI
import ActivityKit

@main
struct OfuqLiveActivityBundle: WidgetBundle {
	var body: some Widget {
		OfuqDownloadLiveActivity()
	}
}

struct OfuqDownloadLiveActivity: Widget {
	var body: some WidgetConfiguration {
		ActivityConfiguration(for: OfuqDownloadAttributes.self) { context in
			OfuqLockScreenView(state: context.state)
				.activityBackgroundTint(Color.black.opacity(0.72))
				.activitySystemActionForegroundColor(.white)
		} dynamicIsland: { context in
			let state = context.state
			return DynamicIsland {
				DynamicIslandExpandedRegion(.leading) {
					OfuqPhaseIcon(phase: state.phase, size: 30)
						.padding(.leading, 4)
				}
				DynamicIslandExpandedRegion(.trailing) {
					Text(OfuqFormat.percent(state))
						.font(.title3.weight(.semibold).monospacedDigit())
						.foregroundStyle(.white)
						.padding(.trailing, 4)
				}
				DynamicIslandExpandedRegion(.center) {
					Text(state.title)
						.font(.headline)
						.foregroundStyle(.white)
						.lineLimit(1)
				}
				DynamicIslandExpandedRegion(.bottom) {
					VStack(alignment: .leading, spacing: 6) {
						ProgressView(value: OfuqFormat.clamped(state.progress))
							.tint(OfuqFormat.tint(state.phase))
						HStack {
							Text(state.detail)
								.lineLimit(1)
							Spacer(minLength: 8)
							if state.others > 0 {
								Text("+\(state.others)")
							}
						}
						.font(.caption)
						.foregroundStyle(.white.opacity(0.75))
					}
					.padding(.horizontal, 4)
				}
			} compactLeading: {
				OfuqPhaseIcon(phase: state.phase, size: 18)
			} compactTrailing: {
				Text(OfuqFormat.percent(state))
					.font(.caption.weight(.semibold).monospacedDigit())
					.foregroundStyle(OfuqFormat.tint(state.phase))
			} minimal: {
				OfuqRing(progress: state.progress, phase: state.phase)
					.padding(3)
			}
			.keylineTint(OfuqFormat.tint(state.phase))
		}
	}
}

// MARK: - Lock Screen

struct OfuqLockScreenView: View {
	let state: OfuqDownloadAttributes.ContentState

	var body: some View {
		VStack(alignment: .leading, spacing: 10) {
			HStack(spacing: 12) {
				OfuqPhaseIcon(phase: state.phase, size: 36)
				VStack(alignment: .leading, spacing: 2) {
					Text(state.title)
						.font(.headline)
						.foregroundStyle(.white)
						.lineLimit(1)
					Text(state.detail)
						.font(.subheadline)
						.foregroundStyle(.white.opacity(0.75))
						.lineLimit(1)
				}
				Spacer(minLength: 8)
				VStack(alignment: .trailing, spacing: 2) {
					Text(OfuqFormat.percent(state))
						.font(.title2.weight(.bold).monospacedDigit())
						.foregroundStyle(.white)
					if state.others > 0 {
						Text("+\(state.others)")
							.font(.caption.weight(.semibold))
							.foregroundStyle(.white.opacity(0.7))
					}
				}
			}
			ProgressView(value: OfuqFormat.clamped(state.progress))
				.tint(OfuqFormat.tint(state.phase))
		}
		.padding(16)
	}
}

// MARK: - Parts

struct OfuqPhaseIcon: View {
	let phase: OfuqDownloadAttributes.ContentState.Phase
	let size: CGFloat

	var body: some View {
		Image(systemName: OfuqFormat.symbol(phase))
			.font(.system(size: size * 0.62, weight: .semibold))
			.foregroundStyle(OfuqFormat.tint(phase))
			.frame(width: size, height: size)
	}
}

struct OfuqRing: View {
	let progress: Double
	let phase: OfuqDownloadAttributes.ContentState.Phase

	var body: some View {
		ZStack {
			Circle()
				.stroke(Color.white.opacity(0.25), lineWidth: 2.5)
			Circle()
				.trim(from: 0, to: max(0.03, OfuqFormat.clamped(progress)))
				.stroke(OfuqFormat.tint(phase), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
				.rotationEffect(.degrees(-90))
		}
	}
}

enum OfuqFormat {
	static func clamped(_ value: Double) -> Double {
		guard value.isFinite else { return 0 }
		return min(max(value, 0), 1)
	}

	static func percent(_ state: OfuqDownloadAttributes.ContentState) -> String {
		switch state.phase {
		case .done:
			return "✓"
		case .failed:
			return "!"
		default:
			return "\(Int((clamped(state.progress) * 100).rounded(.down)))%"
		}
	}

	static func symbol(_ phase: OfuqDownloadAttributes.ContentState.Phase) -> String {
		switch phase {
		case .downloading: return "arrow.down.circle.fill"
		case .background:  return "arrow.down.circle"
		case .waiting:     return "clock.fill"
		case .paused:      return "pause.circle.fill"
		case .verifying:   return "checkmark.shield.fill"
		case .done:        return "checkmark.circle.fill"
		case .failed:      return "exclamationmark.circle.fill"
		}
	}

	static func tint(_ phase: OfuqDownloadAttributes.ContentState.Phase) -> Color {
		switch phase {
		case .downloading, .background, .verifying:
			return Color(red: 0.36, green: 0.55, blue: 1.0)
		case .waiting, .paused:
			return .orange
		case .done:
			return .green
		case .failed:
			return .red
		}
	}
}
