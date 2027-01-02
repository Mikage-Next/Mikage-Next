import XCTest
@testable import VNCore

final class AppReleaseTests: XCTestCase {
    func testVersionsCompareByNumber() throws {
        func version(_ text: String) throws -> AppVersion { try XCTUnwrap(AppVersion(text), text) }
        XCTAssertTrue(try version("0.9.0") < version("0.10.0"))
        XCTAssertTrue(try version("v0.2.0") < version("0.2.1"))
        XCTAssertEqual(try version("1.0"), try version("1.0.0"))
        XCTAssertFalse(try version("0.2.0") < version("v0.2.0"))
        for text in ["", "v", "unknown", "1.", "1..2", "1.2-beta", "1.-2"] {
            XCTAssertNil(AppVersion(text), text)
        }
    }

    private let answer = #"""
    {"tag_name":"v0.3.0","html_url":"https://github.com/Mikage-Next/Mikage-Next/releases/tag/v0.3.0",
     "published_at":"2027-01-10T04:47:36Z","body":"notes",
     "assets":[{"name":"notes.txt","size":1,"browser_download_url":"https://github.com/a/notes.txt"},
               {"name":"Mikage-0.3.0-unsigned.ipa","size":109184926,
                "browser_download_url":"https://github.com/Mikage-Next/Mikage-Next/releases/download/v0.3.0/Mikage-0.3.0-unsigned.ipa"}]}
    """#

    func testReadsGitHubsRelease() throws {
        let release = try AppRelease(gitHub: Data(answer.utf8))
        XCTAssertEqual(release.version, "0.3.0")
        XCTAssertEqual(release.ipaURL?.lastPathComponent, "Mikage-0.3.0-unsigned.ipa")
        XCTAssertEqual(release.ipaSize, 109_184_926)
        XCTAssertEqual(release.publishedAt, Date(timeIntervalSince1970: 1_799_556_456))
        XCTAssertTrue(release.isNewer(than: "0.2.0"))
        XCTAssertFalse(release.isNewer(than: "0.3.0"))
        XCTAssertFalse(release.isNewer(than: "0.4"))
        XCTAssertFalse(release.isNewer(than: "unknown"))
        XCTAssertEqual(try JSONDecoder().decode(AppRelease.self, from: JSONEncoder().encode(release)), release)
    }

    func testOnlyGitHubAddressesAreKept() throws {
        let elsewhere = answer.replacingOccurrences(of: "https://github.com/Mikage-Next/Mikage-Next/releases/download", with: "https://example.com")
        XCTAssertNil(try AppRelease(gitHub: Data(elsewhere.utf8)).ipaURL)
        XCTAssertThrowsError(try AppRelease(gitHub: Data(answer.replacingOccurrences(of: "https://github.com", with: "http://github.com").utf8)))
        XCTAssertThrowsError(try AppRelease(gitHub: Data(#"{"message":"Not Found"}"#.utf8)))
    }

    /// The layout of 0.2.0's release, with GitHub's line endings.
    private let notes = """
    ## 更新内容

    ### 新功能

    - **超分辨率**：画面更清晰。
      需要支持的设备。
    - **新的启动动画**

    ### 引擎

    ### 其他

    - 默认使用瀑布流。

    ## 安装

    - 下载 IPA 并签名。

    ---

    ## What’s new

    - **Super Resolution**: cleaner lines.
    * The library uses Masonry.

    The IPA is unsigned: sign it yourself.

    Built by [iOS build #585](https://github.com).
    """.replacingOccurrences(of: "\n", with: "\r\n")

    func testNotesKeepOnlyWhatChanged() {
        XCTAssertEqual(ReleaseNotes(notes, chinese: true)?.lines, [
            .heading("新功能"), .item("**超分辨率**：画面更清晰。 需要支持的设备。"), .item("**新的启动动画**"),
            .heading("其他"), .item("默认使用瀑布流。")
        ])
        XCTAssertEqual(ReleaseNotes(notes, chinese: false)?.lines, [
            .item("**Super Resolution**: cleaner lines."), .item("The library uses Masonry.")
        ])
    }

    func testNotesWithoutTheSectionAreNotShown() {
        let first = "Mikage 的第一个Release。\n\n## 安装\n\n- 下载\n\n---\n\nFirst release of Mikage."
        XCTAssertNil(ReleaseNotes(first, chinese: true))
        XCTAssertNil(ReleaseNotes(first, chinese: false))
        XCTAssertNil(ReleaseNotes("", chinese: true))
        XCTAssertNil(ReleaseNotes("## 更新内容\n\n见下文。", chinese: true))
        XCTAssertNotNil(ReleaseNotes("## What's new\n- One", chinese: false), "a text in one language needs no rule")
    }

    /// The changelogs in the repository follow docs/releases/README.md.
    func testRepositoryChangelogsCanBeRead() throws {
        let folder = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/releases")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { AppVersion($0.deletingPathExtension().lastPathComponent) != nil }
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertNotNil(ReleaseNotes(text, chinese: true), file.lastPathComponent)
            XCTAssertNotNil(ReleaseNotes(text, chinese: false), file.lastPathComponent)
        }
    }
}
