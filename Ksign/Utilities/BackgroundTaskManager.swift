//
//  BackgroundTaskManager.swift
//  Feather
//
//  Created by Nagata Asami on 4/1/26.
//

import Foundation
import BackgroundTasks
import CryptoKit

@available(iOS 26.0, *)
class BackgroundTaskManager: ObservableObject {
    static let shared = BackgroundTaskManager()
    
    private let baseId = "\(Bundle.main.bundleIdentifier!).userTask"
    
    private var activeTasks: [String: BGContinuedProcessingTask] = [:]
    private var registeredTasks: Set<String> = []
    
    func startTask(for downloadId: String, filename: String) {
        let taskIdentifier = "\(baseId).\(downloadId.md5)"
        
        if !registeredTasks.contains(taskIdentifier) {
            BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
                guard let task = task as? BGContinuedProcessingTask else { return }
                self.activeTasks[task.identifier] = task
                
                task.expirationHandler = {
                    // Ofuq: iOS needs the time back. The download is not lost: iOS downloads the rest
                    // itself (see BackgroundTransfer), and it can still be cancelled in Downloads.
                    DispatchQueue.main.async {
                        DownloadManager.shared.handOffToBackground(downloadId)
                    }
                    self.activeTasks.removeValue(forKey: task.identifier)
                }
            }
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
    
    /// Ofuq: `title` is the app's name (the request was made with the file name).
    func updateProgress(for downloadId: String, progress: Double, title: String? = nil) {
        let taskIdentifier = "\(baseId).\(downloadId.md5)"
        
        guard let task = activeTasks[taskIdentifier] else { return }
        task.progress.totalUnitCount = 100
        task.progress.completedUnitCount = Int64(progress * 100)
        
        task.updateTitle(title ?? task.title, subtitle: "\(Int(progress * 100))%")
        
        if task.progress.completedUnitCount == task.progress.totalUnitCount {
            stopTask(for: downloadId, success: true)
        }
    }
    
    func stopTask(for downloadId: String, success: Bool) {
        let taskIdentifier = "\(baseId).\(downloadId.md5)"
        guard let task = activeTasks[taskIdentifier] else { return }
        
        task.setTaskCompleted(success: success)
        activeTasks.removeValue(forKey: taskIdentifier)
    }
}

extension String {
    var md5: String {
        Insecure.MD5.hash(data: Data(self.utf8)).map { String(format: "%02hhx", $0) }.joined()
    }
}
