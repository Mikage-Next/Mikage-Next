import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A version such as 0.10.0, compared number by number.
public struct AppVersion: Comparable, Equatable, Sendable {
    private let numbers: [Int]

    /// Nil for anything but numbers with dots between them; a leading "v",
    /// as in a tag, is dropped.
    public init?(_ text: String) {
        let plain = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = (plain.lowercased().hasPrefix("v") ? plain.dropFirst() : plain[...])
            .split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { part in
            part.utf8.allSatisfy { (48...57).contains($0) } ? Int(part) : nil
        }
        guard !numbers.isEmpty, numbers.count == parts.count else { return nil }
        self.numbers = numbers
    }

    private func number(_ index: Int) -> Int { index < numbers.count ? numbers[index] : 0 }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        for index in 0..<max(lhs.numbers.count, rhs.numbers.count) where lhs.number(index) != rhs.number(index) {
            return lhs.number(index) < rhs.number(index)
        }
        return false
    }

    /// 1.0 and 1.0.0 are the same version.
    public static func == (lhs: AppVersion, rhs: AppVersion) -> Bool {
        !(lhs < rhs) && !(rhs < lhs)
    }
}

/// A published release of Mikage on GitHub.
public struct AppRelease: Codable, Equatable, Sendable {
    /// Without the tag's "v".
    public var version: String
    public var publishedAt: Date?
    public var pageURL: URL
    /// The release's IPA, which is unsigned.
    public var ipaURL: URL?
    public var ipaSize: Int64?
    /// The release text, in Markdown.
    public var body: String

    public init(version: String, publishedAt: Date?, pageURL: URL, ipaURL: URL?, ipaSize: Int64?, body: String) {
        self.version = version
        self.publishedAt = publishedAt
        self.pageURL = pageURL
        self.ipaURL = ipaURL
        self.ipaSize = ipaSize
        self.body = body
    }

    public func isNewer(than version: String) -> Bool {
        guard let own = AppVersion(self.version), let other = AppVersion(version) else { return false }
        return own > other
    }

    private struct Response: Decodable {
        struct Asset: Decodable {
            var name: String
            var size: Int64?
            var browser_download_url: String
        }
        var tag_name: String
        var html_url: String
        var published_at: String?
        var body: String?
        var assets: [Asset]?
    }

    /// Reads GitHub's answer about one release.
    public init(gitHub data: Data) throws {
        let response = try JSONDecoder().decode(Response.self, from: data)
        guard AppVersion(response.tag_name) != nil, let page = Self.gitHubURL(response.html_url) else {
            throw URLError(.cannotParseResponse)
        }
        let ipa = response.assets?.first { $0.name.lowercased().hasSuffix(".ipa") }
        let tag = response.tag_name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(
            version: tag.lowercased().hasPrefix("v") ? String(tag.dropFirst()) : tag,
            publishedAt: response.published_at.flatMap { ISO8601DateFormatter().date(from: $0) },
            pageURL: page,
            ipaURL: ipa.flatMap { Self.gitHubURL($0.browser_download_url) },
            ipaSize: ipa?.size,
            body: response.body ?? ""
        )
    }

    private static func gitHubURL(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme == "https", url.host == "github.com" else { return nil }
        return url
    }

    /// The newest release; GitHub leaves drafts and prereleases out of it.
    public static func latest(session: URLSession = .shared) async throws -> AppRelease {
        let url = URL(string: "https://api.github.com/repos/Mikage-Next/Mikage-Next/releases/latest")!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue(MetadataHTTP.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try AppRelease(gitHub: data)
    }
}

/// What changed in a release, read from its text.
///
/// The text is Chinese, a horizontal rule, then English (see
/// docs/releases/README.md). Only the headings and list items of the section
/// named "更新内容" or "What's new" are kept, so how to install and known
/// problems stay on GitHub.
public struct ReleaseNotes: Equatable, Sendable {
    public enum Line: Equatable, Sendable {
        case heading(String)
        /// May hold inline Markdown.
        case item(String)
    }

    public let lines: [Line]

    /// Nil when the text has no such section in that language.
    public init?(_ body: String, chinese: Bool) {
        let all = body.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let part: ArraySlice<String>
        if let rule = all.firstIndex(where: Self.isRule) {
            part = chinese ? all[..<rule] : all[(rule + 1)...]
        } else {
            part = all[...]
        }

        let wanted = chinese ? "更新内容" : "what's new"
        guard let title = part.firstIndex(where: { line in
            guard let heading = Self.heading(line), heading.level <= 2 else { return false }
            return heading.text.replacingOccurrences(of: "’", with: "'").lowercased() == wanted
        }) else { return nil }

        var lines: [Line] = []
        var inItem = false
        for line in part[(title + 1)...] {
            let text = line.trimmingCharacters(in: .whitespaces)
            if let heading = Self.heading(line) {
                if heading.level <= 2 { break }
                lines.append(.heading(heading.text))
                inItem = false
            } else if let item = Self.item(text) {
                lines.append(.item(item))
                inItem = true
            } else if text.isEmpty {
                inItem = false
            } else if inItem, case .item(let start)? = lines.last {
                lines[lines.count - 1] = .item(start + " " + text)
            }
        }
        // A heading with nothing under it says nothing.
        self.lines = lines.enumerated().filter { index, line in
            guard case .heading = line else { return true }
            guard index + 1 < lines.count, case .item = lines[index + 1] else { return false }
            return true
        }.map(\.element)
        if self.lines.isEmpty { return nil }
    }

    private static func isRule(_ line: String) -> Bool {
        let text = line.trimmingCharacters(in: .whitespaces)
        return text.count >= 3 && text.allSatisfy { $0 == "-" }
    }

    private static func heading(_ line: String) -> (level: Int, text: String)? {
        let level = line.prefix { $0 == "#" }.count
        guard (1...6).contains(level), line.dropFirst(level).first == " " else { return nil }
        let text = line.dropFirst(level).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : (level, text)
    }

    private static func item(_ text: String) -> String? {
        guard let mark = text.first, "-*+".contains(mark), text.dropFirst().first == " " else { return nil }
        let item = text.dropFirst(2).trimmingCharacters(in: .whitespaces)
        return item.isEmpty ? nil : item
    }
}
