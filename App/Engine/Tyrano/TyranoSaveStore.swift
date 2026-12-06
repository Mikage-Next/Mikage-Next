// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The game's storage keys on disk, in `<game>/savedata/tyrano/`: one file
/// per key. For ordinary keys the name is `<key>.sav` and the content the
/// stored string, which is what a PC TyranoScript game saving in its "file"
/// mode writes next to its exe, so those saves can be copied in.
final class TyranoSaveStore: @unchecked Sendable {
    private static let fileExtension = "sav"
    private static let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-".utf8)

    let folder: URL
    private let queue = DispatchQueue(label: "mikage.tyrano.saves")

    init(folder: URL) {
        self.folder = folder
    }

    /// Creates the folder if it is not there yet.
    func prepareFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Every stored key and value in `folder`. Files whose names don't decode
    /// or whose content isn't UTF-8 are left out.
    static func load(from folder: URL) throws -> [String: String] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return [:] }
        var result: [String: String] = [:]
        for name in try fm.contentsOfDirectory(atPath: folder.path) {
            guard name.hasSuffix("." + fileExtension), let key = decodeKey(String(name.dropLast(fileExtension.count + 1))),
                  let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
                  let value = String(data: data, encoding: .utf8) else { continue }
            result[key] = value
        }
        return result
    }

    /// The file name for `key`: bytes outside [A-Za-z0-9._-] as %XX.
    static func fileName(for key: String) -> String {
        var name = ""
        for byte in key.utf8 {
            if allowed.contains(byte) {
                name.append(Character(UnicodeScalar(byte)))
            } else {
                name += String(format: "%%%02X", UInt32(byte))
            }
        }
        return name + "." + fileExtension
    }

    static func decodeKey(_ encoded: String) -> String? {
        var bytes: [UInt8] = []
        let source = Array(encoded.utf8)
        var index = 0
        while index < source.count {
            if source[index] == UInt8(ascii: "%") {
                guard index + 2 < source.count,
                      let high = hexValue(source[index + 1]), let low = hexValue(source[index + 2]) else { return nil }
                bytes.append(high << 4 | low)
                index += 3
            } else {
                bytes.append(source[index])
                index += 1
            }
        }
        return String(bytes: bytes, encoding: .utf8)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return byte - UInt8(ascii: "A") + 10
        default: return nil
        }
    }

    /// Queues an atomic write of `value` under `key`.
    func set(_ key: String, _ value: String) {
        let url = folder.appendingPathComponent(Self.fileName(for: key))
        queue.async {
            do {
                try Data(value.utf8).write(to: url, options: .atomic)
            } catch {
                AppDiagnostics.shared.event("tyrano", "save.writeFailed", ["error": error.localizedDescription])
            }
        }
    }

    func remove(_ key: String) {
        let url = folder.appendingPathComponent(Self.fileName(for: key))
        queue.async {
            do {
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            } catch {
                AppDiagnostics.shared.event("tyrano", "save.writeFailed", ["error": error.localizedDescription])
            }
        }
    }

    /// Deletes every key's file; other files in the folder stay.
    func clear() {
        let folder = folder
        queue.async {
            do {
                for name in try FileManager.default.contentsOfDirectory(atPath: folder.path)
                where name.hasSuffix("." + Self.fileExtension) {
                    try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
                }
            } catch {
                AppDiagnostics.shared.event("tyrano", "save.writeFailed", ["error": error.localizedDescription])
            }
        }
    }

    /// Waits for the queued writes.
    func flush() {
        queue.sync {}
    }
}
