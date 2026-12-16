// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Package disc images (.iso, .img, .mdf) that a runtime reads in place:
/// BISHOP's BSXX games ship on DVDs, and MikageBSXX opens the image itself
/// (ISO 9660, Joliet and UDF), so the files are never extracted.
public enum DiscImage {
    /// Names a disc image can have. An .mdf (Alcohol) image of a DVD has
    /// 2048-byte sectors like an ISO; a raw CD image doesn't, and the volume
    /// descriptor check turns it down.
    public static let extensions: Set<String> = ["iso", "img", "mdf"]

    /// How far into an image its file tree is searched for a name. The
    /// directories of a package disc sit near the start of the image.
    static let searchedBytes = 16 << 20

    public static func hasImageName(_ url: URL) -> Bool {
        extensions.contains(GameScanner.normalized(url.pathExtension))
    }

    /// Whether the file has an ISO 9660 or UDF volume descriptor in sectors
    /// 16 to 31 (CD001, BEA01, NSR02 or NSR03 at byte 1).
    public static func hasVolumeDescriptor(_ url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        guard (try? file.seek(toOffset: 16 * 2048)) != nil,
              let data = try? file.read(upToCount: 16 * 2048) else { return false }
        let ids = ["CD001", "BEA01", "NSR02", "NSR03"].map { Array($0.utf8) }
        var offset = 0
        while offset + 6 <= data.count {
            let id = Array(data[data.startIndex + offset + 1 ..< data.startIndex + offset + 6])
            if ids.contains(id) { return true }
            offset += 2048
        }
        return false
    }

    /// Whether the image's file tree (its first `searchedBytes`) names a file
    /// `name`, in any of the forms images store names in: 8-bit (ISO 9660,
    /// UDF with 8-bit characters) or UTF-16 big-endian (Joliet, UDF with
    /// 16-bit characters), any letter case.
    public static func names(_ name: String, in url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        let narrow = Data(name.lowercased().utf8)
        let wide = Data(narrow.flatMap { [UInt8(0), $0] })
        var tail = Data()
        var read = 0
        while read < searchedBytes {
            guard let chunk = try? file.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
            read += chunk.count
            var bytes = tail
            bytes.append(Data(chunk.map { ($0 >= 0x41 && $0 <= 0x5A) ? $0 | 0x20 : $0 }))
            if bytes.range(of: narrow) != nil || bytes.range(of: wide) != nil { return true }
            tail = bytes.suffix(wide.count)
        }
        return false
    }

    /// Answers already found, by path, size and date, since every library
    /// scan asks again.
    private final class Answers: @unchecked Sendable {
        let lock = NSLock()
        var known: [String: (size: Int, date: Date?, answer: Bool)] = [:]
    }
    private static let answers = Answers()

    /// A disc image of a BSXX game: an image name, a volume descriptor and
    /// bsxx.dat in its file tree.
    public static func isBSXXImage(_ url: URL) -> Bool {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        guard hasImageName(url), let values = try? url.resourceValues(forKeys: keys),
              values.isRegularFile == true, values.isSymbolicLink != true else { return false }
        let size = values.fileSize ?? 0
        let date = values.contentModificationDate
        let key = url.standardizedFileURL.path
        answers.lock.lock()
        let cached = answers.known[key]
        answers.lock.unlock()
        if let cached, cached.size == size, cached.date == date { return cached.answer }
        let answer = hasVolumeDescriptor(url) && names("bsxx.dat", in: url)
        answers.lock.lock()
        answers.known[key] = (size, date, answer)
        answers.lock.unlock()
        return answer
    }
}
