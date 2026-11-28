import Foundation

enum LogLevel: String, Comparable, CaseIterable, Sendable {
    case debug = "DEBUG"
    case info = "INFO"
    case warn = "WARN"
    case error = "ERROR"

    var severityRank: Int {
        switch self {
        case .debug: return 0
        case .info: return 1
        case .warn: return 2
        case .error: return 3
        }
    }

    static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.severityRank < rhs.severityRank
    }
}

final class DataDonorLogger: @unchecked Sendable {
    static let shared = DataDonorLogger()
    
    private let logQueue = DispatchQueue(label: "la.tsel.datadonor.logger")
    private let maxDaysToKeep = 7
    private let maxLogFileBytes: UInt64 = 5 * 1024 * 1024
    
    private var currentLogDateString: String?
    private var currentFileHandle: FileHandle?
    private var currentFileBytes: UInt64 = 0
    
    private var logsDirectory: URL {
        let paths = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)
        let docsDirectory = paths[0]
        let logsDir = docsDirectory.appendingPathComponent("Logs", isDirectory: true)
        
        if !FileManager.default.fileExists(atPath: logsDir.path) {
            try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        }
        return logsDir
    }
    
    // Accessed exclusively on `logQueue` (DateFormatter is not thread-safe).
    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
    
    private let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()
    
    private init() {
        cleanOldLogs()
    }
    
    private func fileHandle(for dateString: String) -> FileHandle? {
        if currentLogDateString == dateString, let handle = currentFileHandle {
            return handle
        }

        let rolledDay = (currentLogDateString != nil && currentLogDateString != dateString)
        try? currentFileHandle?.close()
        currentFileHandle = nil
        currentLogDateString = nil
        currentFileBytes = 0

        if rolledDay {
            cleanOldLogsOnQueue()
        }
        
        let fileURL = logsDirectory.appendingPathComponent("log_\(dateString).txt")
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            FileManager.default.createFile(
                atPath: fileURL.path,
                contents: nil,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
            )
        }
        
        guard let handle = try? FileHandle(forWritingTo: fileURL) else {
            return nil
        }
        let endOffset = (try? handle.seekToEnd()) ?? 0
        currentLogDateString = dateString
        currentFileHandle = handle
        currentFileBytes = endOffset
        return handle
    }

    /// Caps any single daily log file at `maxLogFileBytes` (5 MB) by retaining the newest half
    /// on a newline boundary so runaway error loops can never exhaust Documents storage.
    private func rotateInPlaceIfOversize(dateString: String, incomingBytes: UInt64) {
        guard currentFileBytes + incomingBytes > maxLogFileBytes else { return }
        try? currentFileHandle?.close()
        currentFileHandle = nil
        currentLogDateString = nil
        currentFileBytes = 0

        let fileURL = logsDirectory.appendingPathComponent("log_\(dateString).txt")
        if let existing = try? Data(contentsOf: fileURL) {
            let keepTarget = Int(maxLogFileBytes / 2)
            let tailSlice: Data
            if existing.count > keepTarget {
                let startIdx = existing.count - keepTarget
                if let nlIdx = existing[startIdx...].firstIndex(of: 0x0A), nlIdx + 1 < existing.endIndex {
                    tailSlice = Data(existing[(nlIdx + 1)...])
                } else {
                    tailSlice = Data(existing[startIdx...])
                }
            } else {
                tailSlice = Data()
            }
            try? tailSlice.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }
    
    func log(_ message: String, level: LogLevel = .info) {
        let date = Date()
        
        logQueue.async { [self] in
            let dateString = dateFormatter.string(from: date)
            let timestamp = timestampFormatter.string(from: date)
            let logLine = "[\(level.rawValue)] [\(timestamp)] \(message)\n"
            
            #if DEBUG
            print(logLine, terminator: "")
            #endif
            
            guard let data = logLine.data(using: .utf8) else { return }
            if fileHandle(for: dateString) != nil {
                rotateInPlaceIfOversize(dateString: dateString, incomingBytes: UInt64(data.count))
                guard let activeHandle = fileHandle(for: dateString) else { return }
                do {
                    try activeHandle.write(contentsOf: data)
                    currentFileBytes += UInt64(data.count)
                } catch {
                    // Handle may have been invalidated if the file was removed; reopen once.
                    try? currentFileHandle?.close()
                    currentFileHandle = nil
                    currentLogDateString = nil
                    currentFileBytes = 0
                    if let retryHandle = fileHandle(for: dateString) {
                        try? retryHandle.write(contentsOf: data)
                        currentFileBytes += UInt64(data.count)
                    }
                }
            }
        }
    }
    
    private func cleanOldLogs() {
        logQueue.async { [self] in
            cleanOldLogsOnQueue()
        }
    }

    private func cleanOldLogsOnQueue() {
        let calendar = Calendar.current
        guard let cutoffDate = calendar.date(byAdding: .day, value: -self.maxDaysToKeep, to: Date()) else {
            return
        }
        
        do {
            let files = try FileManager.default.contentsOfDirectory(
                at: self.logsDirectory,
                includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey]
            )
            for file in files where file.pathExtension == "txt" {
                let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
                let fileDate = (attrs[.modificationDate] as? Date) ?? (attrs[.creationDate] as? Date)
                if let fileDate, fileDate < cutoffDate {
                    try FileManager.default.removeItem(at: file)
                }
            }
        } catch {
            print("Failed to clean old logs: \(error)")
        }
    }

    /// Reads at most the newest `maxLines` log lines across recent daily log files so
    /// `LogViewer` opens instantaneously without loading tens of megabytes into memory.
    func readRecentLogs(maxLines: Int = 5000) async -> [String] {
        guard maxLines > 0 else { return [] }
        return await withCheckedContinuation { continuation in
            logQueue.async { [weak self] in
                guard let self = self else {
                    continuation.resume(returning: [])
                    return
                }
                try? self.currentFileHandle?.synchronize()
                var chunksNewestFirst: [[String]] = []
                var collected = 0
                do {
                    let files = try FileManager.default.contentsOfDirectory(at: self.logsDirectory, includingPropertiesForKeys: nil)
                    // Reverse-sort by filename (log_YYYY-MM-DD.txt) so we read newest days first
                    // and stop as soon as `maxLines` is satisfied.
                    let newestFilesFirst = files
                        .filter { $0.pathExtension == "txt" }
                        .sorted { $0.lastPathComponent > $1.lastPathComponent }

                    for file in newestFilesFirst where collected < maxLines {
                        if let content = try? String(contentsOf: file, encoding: .utf8) {
                            var lines = content.split(whereSeparator: \.isNewline).map(String.init)
                            let remaining = maxLines - collected
                            if lines.count > remaining {
                                lines = Array(lines.suffix(remaining))
                            }
                            if !lines.isEmpty {
                                chunksNewestFirst.append(lines)
                                collected += lines.count
                            }
                        }
                    }
                } catch {
                    print("Failed to read recent logs: \(error)")
                }
                var chronological: [String] = []
                chronological.reserveCapacity(collected)
                for chunk in chunksNewestFirst.reversed() {
                    chronological.append(contentsOf: chunk)
                }
                continuation.resume(returning: chronological)
            }
        }
    }
    
    func readAllLogs() async -> [String] {
        return await withCheckedContinuation { continuation in
            logQueue.async { [weak self] in
                guard let self = self else {
                    continuation.resume(returning: [])
                    return
                }
                try? self.currentFileHandle?.synchronize()
                var allLines: [String] = []
                do {
                    let files = try FileManager.default.contentsOfDirectory(at: self.logsDirectory, includingPropertiesForKeys: [.creationDateKey])
                    let sortedFiles = files.filter { $0.pathExtension == "txt" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
                    
                    for file in sortedFiles {
                        if let content = try? String(contentsOf: file, encoding: .utf8) {
                            allLines.append(contentsOf: content.components(separatedBy: .newlines).filter { !$0.isEmpty })
                        }
                    }
                } catch {
                    print("Failed to read logs: \(error)")
                }
                continuation.resume(returning: allLines)
            }
        }
    }
}
