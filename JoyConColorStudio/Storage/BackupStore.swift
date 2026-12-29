import Foundation
import CryptoKit

struct StoredBackup: Identifiable {
    let url: URL
    let createdAt: Date
    let checksum: String
    let colors: [RGBColor]

    var id: URL { url }
}

@MainActor
final class BackupStore {
    private let fileManager = FileManager.default
    private let root: URL
    private let partialFileName = "backup-in-progress.part"

    init() throws {
        let base = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        root = base.appendingPathComponent("JoyConColorStudio", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        excludeFromDeviceBackup(root)
    }

    func backups(for serial: String) -> [(StoredBackup, Data)] {
        let folder = controllerFolder(serial: serial)
        guard let urls = try? fileManager.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.creationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        return urls
            .filter { $0.pathExtension == "bin" }
            .compactMap { url -> (StoredBackup, Data)? in
                guard let data = try? Data(contentsOf: url),
                      data.count == JoyCon2Protocol.memorySize,
                      let checksum = try? String(contentsOf: checksumURL(for: url), encoding: .utf8)
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                      checksum == sha256(data),
                      let factory = try? JoyCon2Protocol.backupFactoryArea(from: data),
                      let identity = try? JoyCon2Protocol.identify(factoryArea: factory),
                      identity.serial == serial else { return nil }
                let values = try? url.resourceValues(forKeys: [.creationDateKey])
                let record = StoredBackup(
                    url: url,
                    createdAt: values?.creationDate ?? .distantPast,
                    checksum: checksum,
                    colors: identity.colors
                )
                return (record, data)
            }
            .sorted { $0.0.createdAt < $1.0.createdAt }
    }

    func createBackup(
        using session: JoyCon2Session,
        identity: ControllerIdentity,
        progress: @MainActor (Double) -> Void
    ) async throws -> StoredBackup {
        let folder = controllerFolder(serial: identity.serial)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        excludeFromDeviceBackup(folder)

        var data = Data(count: JoyCon2Protocol.memorySize)
        var completed = Data(count: JoyCon2Protocol.blocksPerBackup)
        let partialURL = folder.appendingPathComponent(partialFileName)

        if let partial = try? Data(contentsOf: partialURL),
           partial.count == JoyCon2Protocol.memorySize + JoyCon2Protocol.blocksPerBackup {
            data = partial.prefix(JoyCon2Protocol.memorySize)
            completed = partial.suffix(JoyCon2Protocol.blocksPerBackup)
        }

        let keyRanges = [
            0x1_3000..<0x1_5000,
            0x1F_A000..<0x20_0000,
            0x1_1000..<0x1_3000
        ]
        let keyBlocks = keyRanges.flatMap { range in
            Array((range.lowerBound / JoyCon2Protocol.blockSize)..<(range.upperBound / JoyCon2Protocol.blockSize))
        }
        let keySet = Set(keyBlocks)
        var completedCount = completed.reduce(0) { $0 + ($1 == 1 ? 1 : 0) }

        for block in keyBlocks where completed[block] == 1 {
            let address = block * JoyCon2Protocol.blockSize
            let fresh = try await session.readBlock(at: address)
            let saved = data.subdata(in: address..<(address + JoyCon2Protocol.blockSize))
            if fresh != saved {
                completed[block] = 0
                completedCount -= 1
            }
        }

        let remaining = (0..<JoyCon2Protocol.blocksPerBackup).filter { !keySet.contains($0) }
        let order = keyBlocks + remaining
        var lastCheckpoint = Date()

        do {
            for block in order where completed[block] != 1 {
                try Task.checkCancellation()
                let address = block * JoyCon2Protocol.blockSize
                let bytes = try await session.readBlock(at: address)
                data.replaceSubrange(address..<(address + JoyCon2Protocol.blockSize), with: bytes)
                completed[block] = 1
                completedCount += 1
                progress(Double(completedCount) / Double(JoyCon2Protocol.blocksPerBackup))

                if Date().timeIntervalSince(lastCheckpoint) >= 15 {
                    try savePartial(data: data, completed: completed, to: partialURL)
                    lastCheckpoint = Date()
                }
            }

            try savePartial(data: data, completed: completed, to: partialURL)

            for block in keyBlocks {
                try Task.checkCancellation()
                let address = block * JoyCon2Protocol.blockSize
                let fresh = try await session.readBlock(at: address)
                let saved = data.subdata(in: address..<(address + JoyCon2Protocol.blockSize))
                guard fresh == saved else {
                    completed[block] = 0
                    try savePartial(data: data, completed: completed, to: partialURL)
                    throw BackupStoreError.verificationFailed
                }
            }

            let factory = try JoyCon2Protocol.backupFactoryArea(from: data)
            let backupIdentity = try JoyCon2Protocol.identify(factoryArea: factory)
            guard backupIdentity.serial == identity.serial,
                  backupIdentity.side == identity.side else {
                throw BackupStoreError.controllerChanged
            }

            let checksum = sha256(data)
            let timestamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let fileURL = folder.appendingPathComponent("\(identity.side.rawValue)-\(timestamp)-\(UUID().uuidString.prefix(8)).bin")
            let hashURL = checksumURL(for: fileURL)
            try data.write(to: fileURL, options: .atomic)
            try (checksum + "\n").write(to: hashURL, atomically: true, encoding: .utf8)
            protect(fileURL)
            protect(hashURL)
            excludeFromDeviceBackup(fileURL)
            excludeFromDeviceBackup(hashURL)

            guard let verified = backups(for: identity.serial).first(where: { $0.0.url == fileURL }) else {
                throw BackupStoreError.savedFileInvalid
            }
            try? fileManager.removeItem(at: partialURL)
            progress(1)
            return verified.0
        } catch {
            try? savePartial(data: data, completed: completed, to: partialURL)
            throw error
        }
    }

    func hasWriteLock(for serial: String) -> Bool {
        fileManager.fileExists(atPath: controllerFolder(serial: serial).appendingPathComponent("write-locked").path)
    }

    func hasWriteTest(for serial: String) -> Bool {
        fileManager.fileExists(atPath: controllerFolder(serial: serial).appendingPathComponent("write-tested").path)
    }

    func markWriteTested(for serial: String) throws {
        let url = controllerFolder(serial: serial).appendingPathComponent("write-tested")
        try Data("verified".utf8).write(to: url, options: .atomic)
        protect(url)
    }

    func markWriteLocked(for serial: String) {
        let url = controllerFolder(serial: serial).appendingPathComponent("write-locked")
        try? Data("A write verification failed. Do not write again.".utf8).write(to: url, options: .atomic)
        protect(url)
    }

    private func savePartial(data: Data, completed: Data, to url: URL) throws {
        var combined = data
        combined.append(completed)
        try combined.write(to: url, options: .atomic)
        protect(url)
        excludeFromDeviceBackup(url)
    }

    private func controllerFolder(serial: String) -> URL {
        root.appendingPathComponent(serial, isDirectory: true)
    }

    private func checksumURL(for backup: URL) -> URL {
        backup.deletingPathExtension().appendingPathExtension("sha256")
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func protect(_ url: URL) {
        try? fileManager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
    }

    private func excludeFromDeviceBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = url
        try? mutableURL.setResourceValues(values)
    }
}

enum BackupStoreError: LocalizedError {
    case verificationFailed
    case controllerChanged
    case savedFileInvalid

    var errorDescription: String? {
        switch self {
        case .verificationFailed: return "A leitura de verificação divergiu. O backup parcial foi preservado para retomada."
        case .controllerChanged: return "O número de série mudou durante o backup. O arquivo não foi finalizado."
        case .savedFileInvalid: return "O arquivo de backup não passou na verificação SHA-256."
        }
    }
}
