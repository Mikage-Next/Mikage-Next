// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import WebKit

/// Serves the game's web files to the web view as `mikage-tyrano://game/...`.
/// The page, its scripts, scenarios, images and sound all load through it, so
/// the game runs from its folder without a web server. It matches names
/// ignoring case (games made on Windows often differ in case from what their
/// scripts ask for), answers byte ranges for audio and video, and appends
/// Mikage's patch to the game's own tyrano/libs.js as it is sent.
///
/// WebKit calls the protocol methods on the main thread. Everything else here
/// is guarded by a lock, files are read on a private queue, and a task is
/// only ever called on the main thread while it is still live.
final class TyranoSchemeHandler: NSObject, WKURLSchemeHandler, @unchecked Sendable {
    static let scheme = "mikage-tyrano"
    static let host = "game"

    private static let chunkSize = 512 * 1024
    private static let missingLogLimit = 100

    private let webRoot: URL
    private let libsPatch: Data
    private let queue = DispatchQueue(label: "mikage.tyrano.files", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()
    private var liveTasks = Set<ObjectIdentifier>()
    /// Lower-cased name to real name, per folder path.
    private var listings: [String: [String: String]] = [:]
    private var missingPaths = Set<String>()
    private var mediaExtensions = Set<String>()

    init(webRoot: URL, libsPatch: String) {
        self.webRoot = webRoot
        self.libsPatch = Data(libsPatch.utf8)
        super.init()
    }

    // MARK: - WKURLSchemeHandler

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let box = TaskBox(task: urlSchemeTask)
        locked { _ = liveTasks.insert(box.id) }
        queue.async { [self] in serve(box) }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        let id = ObjectIdentifier(urlSchemeTask as AnyObject)
        locked { _ = liveTasks.remove(id) }
    }

    /// Forgets every task; none of them is called again.
    func stopAll() {
        locked { liveTasks.removeAll() }
    }

    // MARK: - Tasks

    /// A task and its request, read on the main thread where WebKit hands
    /// it over; the file queue only uses `request`.
    private final class TaskBox: @unchecked Sendable {
        let task: WKURLSchemeTask
        let request: URLRequest
        let id: ObjectIdentifier

        init(task: WKURLSchemeTask) {
            self.task = task
            request = task.request
            id = ObjectIdentifier(task as AnyObject)
        }
    }

    /// A file being sent in chunks.
    private final class Transfer: @unchecked Sendable {
        let box: TaskBox
        let handle: FileHandle
        var remaining: UInt64

        init(box: TaskBox, handle: FileHandle, remaining: UInt64) {
            self.box = box
            self.handle = handle
            self.remaining = remaining
        }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func isLive(_ id: ObjectIdentifier) -> Bool {
        locked { liveTasks.contains(id) }
    }

    /// Runs `body` on the main thread if the task is still live there.
    private func onMain(_ box: TaskBox, _ body: @escaping () -> Void) {
        DispatchQueue.main.async { [self] in
            guard isLive(box.id) else { return }
            body()
        }
    }

    private func finish(_ box: TaskBox) {
        box.task.didFinish()
        locked { _ = liveTasks.remove(box.id) }
    }

    private func fail(_ box: TaskBox, _ code: URLError.Code) {
        onMain(box) { [self] in
            box.task.didFailWithError(URLError(code))
            locked { _ = liveTasks.remove(box.id) }
        }
    }

    /// An empty answer with just a status.
    private func respond(_ box: TaskBox, url: URL, status: Int, extra: [String: String] = [:]) {
        var headers = baseHeaders(contentType: "text/plain; charset=utf-8", length: 0)
        for (key, value) in extra { headers[key] = value }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            fail(box, .cannotParseResponse)
            return
        }
        onMain(box) { [self] in
            box.task.didReceive(response)
            finish(box)
        }
    }

    private func baseHeaders(contentType: String, length: UInt64) -> [String: String] {
        [
            "Content-Type": contentType,
            "Content-Length": String(length),
            "Accept-Ranges": "bytes",
            "Access-Control-Allow-Origin": "*",
            "Cache-Control": "no-cache"
        ]
    }

    // MARK: - Serving

    /// Runs on the file queue.
    private func serve(_ box: TaskBox) {
        guard isLive(box.id) else { return }
        let request = box.request
        guard let url = request.url else {
            fail(box, .badURL)
            return
        }

        var components: [String] = []
        for part in url.path.split(separator: "/", omittingEmptySubsequences: true) where part != "." {
            if part == ".." {
                respond(box, url: url, status: 403)
                return
            }
            components.append(String(part))
        }
        if components.isEmpty { components = ["index.html"] }

        guard let file = resolve(components) ?? substitute(for: components) else {
            logMissing(components.joined(separator: "/"))
            respond(box, url: url, status: 404)
            return
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path))
            .flatMap { ($0[.size] as? NSNumber)?.uint64Value } ?? 0
        let ext = file.pathExtension.lowercased()
        logMedia(ext)
        let contentType = Self.contentType(forExtension: ext)
        let isHead = request.httpMethod?.uppercased() == "HEAD"

        // The game's engine script gets Mikage's patch after it, whole.
        if components.map({ $0.lowercased() }) == ["tyrano", "libs.js"] {
            guard var body = try? Data(contentsOf: file) else {
                respond(box, url: url, status: 404)
                return
            }
            body.append(Data("\n".utf8))
            body.append(libsPatch)
            let headers = baseHeaders(contentType: contentType, length: UInt64(body.count))
            guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) else {
                fail(box, .cannotParseResponse)
                return
            }
            let data = body
            onMain(box) { [self] in
                box.task.didReceive(response)
                if !isHead { box.task.didReceive(data) }
                finish(box)
            }
            return
        }

        var status = 200
        var start: UInt64 = 0
        var length = size
        var headers = baseHeaders(contentType: contentType, length: size)
        if size > 0, let value = request.value(forHTTPHeaderField: "Range"), let range = Self.parseRange(value, total: size) {
            switch range {
            case .unsatisfiable:
                respond(box, url: url, status: 416, extra: ["Content-Range": "bytes */\(size)"])
                return
            case .bytes(let first, let last):
                status = 206
                start = first
                length = last - first + 1
                headers["Content-Length"] = String(length)
                headers["Content-Range"] = "bytes \(first)-\(last)/\(size)"
            }
        }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            fail(box, .cannotParseResponse)
            return
        }
        if isHead || length == 0 {
            onMain(box) { [self] in
                box.task.didReceive(response)
                finish(box)
            }
            return
        }

        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: file)
            try handle.seek(toOffset: start)
        } catch {
            fail(box, .cannotOpenFile)
            return
        }
        let transfer = Transfer(box: box, handle: handle, remaining: length)
        onMain(box) { [self] in
            box.task.didReceive(response)
            queue.async { [self] in pump(transfer) }
        }
    }

    /// Reads and sends one chunk, and asks for the next once the web view has
    /// it, so a long file never waits in memory.
    private func pump(_ transfer: Transfer) {
        let box = transfer.box
        guard isLive(box.id) else {
            try? transfer.handle.close()
            return
        }
        let count = Int(min(UInt64(Self.chunkSize), transfer.remaining))
        let data = try? transfer.handle.read(upToCount: count)
        guard let chunk = data, !chunk.isEmpty else {
            try? transfer.handle.close()
            fail(box, .cannotDecodeContentData)
            return
        }
        transfer.remaining -= UInt64(chunk.count)
        let done = transfer.remaining == 0
        DispatchQueue.main.async { [self] in
            guard isLive(box.id) else {
                try? transfer.handle.close()
                return
            }
            box.task.didReceive(chunk)
            if done {
                try? transfer.handle.close()
                finish(box)
            } else {
                queue.async { [self] in pump(transfer) }
            }
        }
    }

    // MARK: - Files

    /// The file under the web root for `components`, matching each name
    /// exactly first and then ignoring case.
    private func resolve(_ components: [String]) -> URL? {
        var current = webRoot
        for component in components {
            let exact = current.appendingPathComponent(component)
            if FileManager.default.fileExists(atPath: exact.path) {
                current = exact
                continue
            }
            guard let name = listing(of: current)[component.lowercased()] else { return nil }
            current = current.appendingPathComponent(name)
        }
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: current.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return nil }
        return current
    }

    /// On Safari, TyranoScript asks for `x.m4a` where the script says
    /// `x.ogg`, expecting browser releases to ship both. PC releases carry
    /// only the .ogg (or .mp3), which WebKit plays on current iOS, so that
    /// file is served instead. Without it the engine waits on a sound that
    /// never loads and the game stops on a black screen.
    private func substitute(for components: [String]) -> URL? {
        guard let last = components.last else { return nil }
        let name = last as NSString
        guard name.pathExtension.lowercased() == "m4a" else { return nil }
        for ext in ["ogg", "mp3"] {
            let alternative = Array(components.dropLast()) + [name.deletingPathExtension + "." + ext]
            if let file = resolve(alternative) {
                if locked({ mediaExtensions.insert("m4a->" + ext).inserted }) {
                    AppDiagnostics.shared.event("tyrano", "media.substituted", ["from": "m4a", "to": ext])
                }
                return file
            }
        }
        return nil
    }

    private func listing(of directory: URL) -> [String: String] {
        let key = directory.path
        if let cached = locked({ listings[key] }) { return cached }
        var table: [String: String] = [:]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: key)) ?? [] {
            let lower = name.lowercased()
            // With two spellings, the first by name wins, the same each time.
            if let existing = table[lower], existing < name { continue }
            table[lower] = name
        }
        locked { listings[key] = table }
        return table
    }

    private func logMissing(_ path: String) {
        let shouldLog = locked { () -> Bool in
            guard missingPaths.count < Self.missingLogLimit else { return false }
            return missingPaths.insert(path).inserted
        }
        if shouldLog {
            AppDiagnostics.shared.event("tyrano", "file.missing", ["path": path])
        }
    }

    /// Which sound and video formats the game uses, once per format.
    private func logMedia(_ ext: String) {
        guard ["ogg", "webm", "ogv"].contains(ext) else { return }
        if locked({ mediaExtensions.insert(ext).inserted }) {
            AppDiagnostics.shared.event("tyrano", "media.request", ["ext": ext])
        }
    }

    // MARK: - Headers

    enum ByteRange: Equatable {
        case bytes(first: UInt64, last: UInt64)
        case unsatisfiable
    }

    /// The first range of a `Range: bytes=...` header; nil when the header
    /// isn't one this understands (then the whole file is sent).
    static func parseRange(_ header: String, total: UInt64) -> ByteRange? {
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("bytes="), total > 0 else { return nil }
        let spec = trimmed.dropFirst("bytes=".count).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2 else { return nil }
        switch (UInt64(parts[0]), UInt64(parts[1])) {
        case (let first?, let last?):
            guard last >= first else { return nil }
            guard first < total else { return .unsatisfiable }
            return .bytes(first: first, last: min(last, total - 1))
        case (let first?, nil):
            guard parts[1].isEmpty else { return nil }
            guard first < total else { return .unsatisfiable }
            return .bytes(first: first, last: total - 1)
        case (nil, let suffix?):
            guard parts[0].isEmpty else { return nil }
            guard suffix > 0 else { return .unsatisfiable }
            return .bytes(first: total - min(suffix, total), last: total - 1)
        default:
            return nil
        }
    }

    static func contentType(forExtension ext: String) -> String {
        switch ext {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "ks", "tjs", "txt", "csv": return "text/plain; charset=utf-8"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "bmp": return "image/bmp"
        case "svg": return "image/svg+xml"
        case "mp3": return "audio/mpeg"
        case "m4a", "aac": return "audio/mp4"
        case "ogg", "oga", "opus": return "audio/ogg"
        case "wav": return "audio/wav"
        case "mp4", "m4v": return "video/mp4"
        case "webm": return "video/webm"
        case "ogv": return "video/ogg"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        default: return "application/octet-stream"
        }
    }
}
