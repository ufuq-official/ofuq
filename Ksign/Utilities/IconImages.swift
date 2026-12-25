// Existing non-catalog artwork continues to use Nuke.
import Foundation
import Nuke

extension ImageRequest {
	/// The request for an icon shown `size` points wide.
	static func icon(_ url: URL, size: CGFloat) -> ImageRequest {
		let side: CGFloat
		switch size {
		case ...64:  side = 64
		case ...160: side = 160
		default:     side = 320
		}
		return ImageRequest(
			url: url,
			processors: [ImageProcessors.Resize(size: CGSize(width: side, height: side))]
		)
	}
}

/// Only keep the latest scroll window. A small debounce avoids doing work for skipped rows.
@MainActor
enum IconPrefetcher {
    private static var batch: Task<Void, Never>?

    static func cancel() { batch?.cancel(); batch = nil }

    static func prepare(_ inputs: [IconInput]) {
        cancel()
        guard !inputs.isEmpty else { return }
        batch = Task(priority: .utility) {
            do { try await Task.sleep(nanoseconds: 150_000_000) } catch { return }
            await withTaskGroup(of: Void.self) { group in
                for input in inputs.prefix(6) {
                    group.addTask { _ = await SmartIconService.shared.image(input, nearby: true) }
                }
            }
        }
    }

    static func prefetch(after index: Int, in list: [StoreApp]) {
        guard list.indices.contains(index) else { return }
        prepare(list.dropFirst(index + 1).prefix(6).map { IconInput($0.app, $0.source, game: $0.isGame) })
    }
}
