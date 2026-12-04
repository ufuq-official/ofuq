//
//  IPADownloadManager.swift
//  Ksign
//
//  Created by Nagata Asami on 5/24/25.
//

import SwiftUI
import WebKit
import ZIPFoundation
import Darwin

class IPADownloadManager: NSObject, ObservableObject {
    @Published var downloadItems: [DownloadItem] = []
    
    var activeItems: [DownloadItem] {
        downloadItems.filter { !$0.isFinished }
    }
    
    var finishedItems: [DownloadItem] {
        downloadItems.filter { $0.isFinished }
    }
    
    private var urlSession: URLSession!
    
    override init() {
        super.init()
        setupURLSession()
        loadDownloadedIPAs()
    }
    
    private func setupURLSession() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 3 * 60 * 60
        config.waitsForConnectivity = true
        urlSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func isIPAFile(_ url: URL) -> Bool {
        return url.pathExtension.lowercased() == "ipa"
    }

    func loadDownloadedIPAs() {
        let fileManager = FileManager.default
        
        let downloadDirectory = URL.documentsDirectory.appendingPathComponent("Downloads")
        
        
        let activeDownloads = downloadItems.filter { !$0.isFinished }
        downloadItems.removeAll()
        
        downloadItems.append(contentsOf: activeDownloads)
        
        do {
            try fileManager.createDirectoryIfNeeded(at: downloadDirectory)
            
            let fileURLs = try fileManager.contentsOfDirectory(at: downloadDirectory, includingPropertiesForKeys: [.fileSizeKey], options: [])
            
            for fileURL in fileURLs {
                if isIPAFile(fileURL) {
                    if activeDownloads.contains(where: { $0.localPath == fileURL }) {
                        continue
                    }
                    
                    let attributes = try fileManager.attributesOfItem(atPath: fileURL.path)
                    let fileSize = attributes[.size] as? Int64 ?? 0
                    
                    let item = DownloadItem(
                        title: fileURL.lastPathComponent,
                        url: fileURL,
                        localPath: fileURL,
                        isFinished: true,
                        progress: 1.0,
                        totalBytes: fileSize,
                        bytesDownloaded: fileSize
                    )
                    downloadItems.append(item)
                }
            }
            
        } catch {
            print("Failed to load downloaded IPAs: \(error)")
        }
    }
    
    func startDownload(url: URL, filename: String) {
        let fileManager = FileManager.default
        let downloadDirectory = URL.documentsDirectory.appendingPathComponent("Downloads")
        try? fileManager.createDirectoryIfNeeded(at: downloadDirectory)
        
        let leaf = (filename as NSString).lastPathComponent
        let safeName = leaf.lowercased().hasSuffix(".ipa") ? leaf : leaf + ".ipa"
        let destinationURL = downloadDirectory.appendingPathComponent(safeName)
        let item = DownloadItem(
            title: safeName,
            url: url,
            localPath: destinationURL,
            isFinished: false,
            progress: 0,
            totalBytes: 0,
            bytesDownloaded: 0
        )
        
        DispatchQueue.main.async {
            // One active writer per destination. An existing finished file remains until validation succeeds.
            guard !self.activeItems.contains(where: { $0.localPath == destinationURL }) else { return }
            self.downloadItems.insert(item, at: 0)
            let task = self.urlSession.downloadTask(with: url)
            task.taskDescription = item.id.uuidString
            task.resume()
        }
    }

    func cancelDownload(_ item: DownloadItem) {
        urlSession.getAllTasks { tasks in
            tasks.first { $0.taskDescription == item.id.uuidString }?.cancel()
        }
    }

    func handleITMSServicesURL(_ url: URL, completion: @escaping (Result<String, Error>) -> Void) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let queryItems = components.queryItems,
              let manifestURLString = queryItems.first(where: { $0.name == "url" })?.value,
              let manifestURL = URL(string: manifestURLString) else {
            completion(.failure(NSError(domain: "ITMSError", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid manifest URL"])))
            return
        }
        
        urlSession.dataTask(with: manifestURL) { [weak self] data, response, error in
            guard let self = self else { return }
            if let error = error { completion(.failure(error)); return }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                completion(.failure(DownloadError.httpStatus(http.statusCode)))
                return
            }
            guard let data = data else { completion(.failure(NSError(domain: "ITMSError", code: 2, userInfo: [NSLocalizedDescriptionKey: "No data"]))); return }
            
            self.parseManifestPlist(data) { result in
                switch result {
                case .success(let url):
                    let filename = url.lastPathComponent.isEmpty ? "app.ipa" : url.lastPathComponent
                    self.startDownload(url: url, filename: filename)
                    completion(.success(filename))
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        }.resume()
    }

    func checkFileTypeAndDownload(url: URL, completion: @escaping (Result<String, Error>) -> Void) {
        if isIPAFile(url) {
            startDownload(url: url, filename: url.lastPathComponent)
            completion(.success(url.lastPathComponent))
        } else {
            completion(.failure(NSError(domain: "FileTypeError", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid file type"])))
        }
    }
    
    private func parseManifestPlist(_ data: Data, completion: @escaping (Result<URL, Error>) -> Void) {
        do {
            if let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               let items = plist["items"] as? [[String: Any]],
               let firstItem = items.first,
               let assets = firstItem["assets"] as? [[String: Any]] {
                
                for asset in assets {
                    if let kind = asset["kind"] as? String, kind == "software-package",
                       let urlString = asset["url"] as? String,
                       let url = URL(string: urlString) {
                        completion(.success(url))
                        return
                    }
                }
            }
            completion(.failure(NSError(domain: "ManifestParseError", code: 2, userInfo: [NSLocalizedDescriptionKey: "No IPA URL found"])))
        } catch {
            completion(.failure(error))
        }
    }
}

// The session's serial delegate queue validates the temporary file before it disappears.
extension IPADownloadManager: URLSessionDownloadDelegate {
    private static func validateIPA(at url: URL) throws {
        func invalid() -> NSError {
            NSError(domain: "Ofuq.Download", code: 1, userInfo: [
                NSLocalizedDescriptionKey: String.localized("This file is not a valid IPA.")
            ])
        }

        let archive = try Archive(url: url, accessMode: .read)
        guard let info = archive.first(where: { entry in
            let parts = entry.path.split(separator: "/")
            return parts.count == 3 && parts[0] == "Payload" && parts[1].hasSuffix(".app")
                && parts[2] == "Info.plist" && entry.type == .file
        }), info.uncompressedSize <= 4 * 1024 * 1024 else { throw invalid() }

        var data = Data()
        let checksum = try archive.extract(info) { data.append($0) }
        guard checksum == info.checksum,
              let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let executable = plist["CFBundleExecutable"] as? String, !executable.isEmpty,
              !executable.contains("/"),
              let binary = archive[String(info.path.dropLast("Info.plist".count)) + executable],
              binary.type == .file, binary.uncompressedSize > 0 else { throw invalid() }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = downloadTask.taskDescription,
              let item = DispatchQueue.main.sync(execute: { self.downloadItems.first { $0.id.uuidString == id } })
        else { return }

        do {
            guard let http = downloadTask.response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            guard (200..<300).contains(http.statusCode) else { throw DownloadError.httpStatus(http.statusCode) }
            try Self.validateIPA(at: location)

            // Stage on the destination volume. POSIX rename atomically replaces an older file, or leaves it intact.
            let staged = item.localPath.deletingLastPathComponent().appendingPathComponent("." + id + ".part")
            let files = FileManager.default
            defer { try? files.removeItem(at: staged) }
            try files.moveItem(at: location, to: staged)
            guard Darwin.rename(staged.path, item.localPath.path) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            finish(id: id)
        } catch {
            finish(id: id, error: error)
        }
    }

    private func finish(id: String, error: Error? = nil) {
        DispatchQueue.main.async {
            self.downloadItems.removeAll { $0.id.uuidString == id }
            self.loadDownloadedIPAs()
            if let error, (error as NSError).code != NSURLErrorCancelled {
                UIAlertController.showAlertWithOk(title: .localized("Downloads"), message: error.localizedDescription)
            }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = downloadTask.taskDescription else { return }
        DispatchQueue.main.async {
            guard let index = self.downloadItems.firstIndex(where: { $0.id.uuidString == id }) else { return }
            self.downloadItems[index].progress = totalBytesExpectedToWrite > 0
                ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : 0
            self.downloadItems[index].bytesDownloaded = totalBytesWritten
            self.downloadItems[index].totalBytes = totalBytesExpectedToWrite
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error, let id = task.taskDescription { finish(id: id, error: error) }
    }
}
