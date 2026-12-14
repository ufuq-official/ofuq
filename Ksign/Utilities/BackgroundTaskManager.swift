//
//  BackgroundTaskManager.swift
//  Feather
//
//  Created by Nagata Asami on 4/1/26.
//
//  iOS 26: a download started on screen gets a system task that keeps Ofuq running in the background and
//  shows its progress in a system banner.
//
//  Ofuq: iOS ends such a task when its progress does not move for about 30 seconds. Progress was reported in
//  whole percents, and 1% of a big app on a slow connection takes longer than that, so iOS ended the task in
//  the middle of the download, and the download was cancelled with it. Progress is now reported in
//  ten-thousandths, and an ended task pauses the download (nothing is lost, see
//  DownloadManager.backgroundTimeEnded) instead of cancelling it.
//

import Foundation
import BackgroundTasks
import CryptoKit

@available(iOS 26.0, *)
class BackgroundTaskManager: ObservableObject {
    static let shared = BackgroundTaskManager()

    private let baseId = "\(Bundle.main.bundleIdentifier!).userTask"

	/// Progress is reported in ten-thousandths (see the top of this file).
	private static let _units: Int64 = 10_000

    private var activeTasks: [String: BGContinuedProcessingTask] = [:]
    private var registeredTasks: Set<String> = []
	/// The percent shown under each title, so the banner is only updated when it changes.
	private var _shownPercent: [String: Int] = [:]

	/// Identifiers missing from BGTaskSchedulerPermittedIdentifiers in Info.plist make iOS stop the app when
	/// they are registered. A copy of Ofuq signed with another bundle ID still lists the original one there:
	/// it downloads without this task (silent audio keeps it awake).
	private lazy var _isPermitted: Bool = {
		let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
		return permitted.contains("\(self.baseId).*")
	}()

	/// Main queue.
    func startTask(for downloadId: String, filename: String) {
		guard _isPermitted else { return }
        let taskIdentifier = "\(baseId).\(downloadId.md5)"
		// Already running for this download.
		guard activeTasks[taskIdentifier] == nil else { return }

        if !registeredTasks.contains(taskIdentifier) {
            let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: .main) { [weak self] task in
                guard let self, let task = task as? BGContinuedProcessingTask else { return }
                self.activeTasks[task.identifier] = task
				task.progress.totalUnitCount = Self._units

                task.expirationHandler = { [weak self, weak task] in
					guard let task else { return }
					DispatchQueue.main.async {
						self?.activeTasks.removeValue(forKey: task.identifier)
						self?._shownPercent.removeValue(forKey: task.identifier)
						// Paused, not cancelled: it continues when Ofuq is opened again (or goes on right away when
						// Ofuq is still awake).
						DownloadManager.shared.backgroundTimeEnded(for: downloadId)
						task.setTaskCompleted(success: false)
					}
                }
            }
			guard registered else { return }
            self.registeredTasks.insert(taskIdentifier)
        }

        let request = BGContinuedProcessingTaskRequest(identifier: taskIdentifier, title: filename, subtitle: .localized("Downloading"))
        request.strategy = .queue
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            print(error)
        }
    }

	/// Main queue.
    func updateProgress(for downloadId: String, progress: Double) {
        let taskIdentifier = "\(baseId).\(downloadId.md5)"
        guard let task = activeTasks[taskIdentifier] else { return }

		let progress = min(max(progress, 0), 1)
        task.progress.totalUnitCount = Self._units
        task.progress.completedUnitCount = Int64(progress * Double(Self._units))

		let percent = Int(progress * 100)
		if _shownPercent[taskIdentifier] != percent {
			_shownPercent[taskIdentifier] = percent
			task.updateTitle(task.title, subtitle: "\(percent)%")
		}

        if progress >= 1 {
            stopTask(for: downloadId, success: true)
        }
    }

	/// Main queue.
    func stopTask(for downloadId: String, success: Bool) {
        let taskIdentifier = "\(baseId).\(downloadId.md5)"
        guard let task = activeTasks[taskIdentifier] else { return }

        task.setTaskCompleted(success: success)
        activeTasks.removeValue(forKey: taskIdentifier)
		_shownPercent.removeValue(forKey: taskIdentifier)
    }
}

extension String {
    var md5: String {
        Insecure.MD5.hash(data: Data(self.utf8)).map { String(format: "%02hhx", $0) }.joined()
    }
}
