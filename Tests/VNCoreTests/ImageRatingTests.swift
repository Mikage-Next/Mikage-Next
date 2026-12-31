import XCTest
@testable import VNCore

final class ImageRatingTests: XCTestCase {
    func testVNDBVotesBecomeARating() {
        func rating(_ sexual: Double?, _ violence: Double?) -> ImageRating? {
            ImageRating(sexual: sexual, violence: violence)
        }
        XCTAssertEqual(rating(0, 0), .safe)
        XCTAssertEqual(rating(0.4, 0), .safe)
        XCTAssertEqual(rating(0.5, 0), .suggestive)
        XCTAssertEqual(rating(1.0, 1.4), .suggestive)
        XCTAssertEqual(rating(1.5, 0), .explicit)
        XCTAssertEqual(rating(0, 2), .explicit, "violence counts as much")
        XCTAssertEqual(rating(nil, 0), .safe)
        XCTAssertNil(rating(nil, nil))
    }

    func testBlurLevelsFollowTheRating() {
        XCTAssertFalse(ImageBlur.off.blurs(.explicit))
        XCTAssertTrue(ImageBlur.explicit.blurs(.explicit))
        XCTAssertFalse(ImageBlur.explicit.blurs(.suggestive))
        XCTAssertTrue(ImageBlur.suggestive.blurs(.suggestive))
        XCTAssertFalse(ImageBlur.suggestive.blurs(.safe))
        XCTAssertFalse(ImageBlur.suggestive.blurs(nil), "an image nobody rated is never blurred by itself")
    }

    /// An R18 game whose cover is safe used to be blurred in search results.
    func testMatchThumbnailIsRatedByItsImageNotItsGame() {
        let subject = BangumiSubject(id: 2, name: "Title", images: .init(large: "https://lain.bgm.tv/l/2.jpg"), nsfw: true)
        var match = MatchCandidate(bangumi: subject)
        XCTAssertNil(match.thumbnailRating)

        match.vndb = VNDBVisualNovel(
            id: "v1", title: "Title",
            image: .init(url: "https://t.vndb.org/cv/1.jpg", sexual: 0.2, violence: 0, dims: [256, 363])
        )
        XCTAssertEqual(match.thumbnailURL, "https://t.vndb.org/cv/1.jpg")
        XCTAssertEqual(match.thumbnailRating, .safe)
    }

    func testArtworkSavedByEarlierBuildsStillReads() throws {
        let explicit = try JSONDecoder().decode(ArtworkCandidate.self, from: Data(#"{"url":"a","sensitive":true}"#.utf8))
        XCTAssertEqual(explicit.rating, .explicit)
        let other = try JSONDecoder().decode(ArtworkCandidate.self, from: Data(#"{"url":"b","sensitive":false}"#.utf8))
        XCTAssertNil(other.rating, "it may have been suggestive")

        let suggestive = ArtworkCandidate(url: "c", rating: .suggestive, aspectRatio: 1.5)
        let data = try JSONEncoder().encode(suggestive)
        XCTAssertEqual(try JSONDecoder().decode(ArtworkCandidate.self, from: data), suggestive)
        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(written["sensitive"] as? Bool, false, "earlier builds need the flag")
    }

    func testDetailsSavedBeforeRatingsGetThemFromVNDB() throws {
        let saved = Data(#"""
        {"synopsis":"x","format":5,"tags":[],
         "posters":[{"url":"https://image.example/cover.webp","sensitive":false}],
         "screenshots":[{"url":"https://t.vndb.org/sf/1.jpg","sensitive":false}]}
        """#.utf8)
        var metadata = try JSONDecoder().decode(LinkedMetadata.self, from: saved)
        metadata.overlay(nextmoe: NextMoeWork(
            id: "1", displayName: "X",
            cover: .init(url: "https://image.example/cover.webp", sexual: "safe", source: "vndb")
        ))
        XCTAssertEqual(metadata.posters.map(\.url), ["https://image.example/cover.webp"])
        XCTAssertEqual(metadata.posters.first?.rating, .safe, "NextMoe rates its copy of the cover")
        XCTAssertTrue(metadata.isStale, "NextMoe has no screenshots to rate")

        metadata.takeImages(from: VNDBVisualNovel(
            id: "v17", title: "X",
            image: .init(url: "https://t.vndb.org/cv/1.jpg", sexual: 0.7, violence: 0, dims: nil),
            screenshots: [.init(url: "https://t.vndb.org/sf/1.jpg", sexual: 1.8, violence: 0, dims: [800, 600])]
        ))
        XCTAssertFalse(metadata.isStale)
        XCTAssertEqual(metadata.posters.first?.url, "https://image.example/cover.webp")
        XCTAssertEqual(metadata.posters.first?.rating, .suggestive)
        XCTAssertEqual(metadata.screenshots.map(\.rating), [.explicit])
    }

    func testBlurredArtIsOnlyPickedWhenNothingElseCanLead() {
        var metadata = LinkedMetadata(
            posters: [ArtworkCandidate(url: "poster", rating: .safe, aspectRatio: 0.7)],
            screenshots: [ArtworkCandidate(url: "scene", rating: .explicit, aspectRatio: 16.0 / 9.0)]
        )
        XCTAssertEqual(metadata.banner(blur: .off)?.url, "scene")
        XCTAssertNil(metadata.banner(blur: .explicit), "the poster shows as it is, so it leads")
        XCTAssertEqual(metadata.cardArt.map(\.url), ["scene", "poster"], "both are offered to pick from")

        metadata.posters[0].rating = .explicit
        XCTAssertEqual(metadata.banner(blur: .explicit)?.url, "scene")
        XCTAssertEqual(metadata.poster(blur: .explicit)?.url, "poster")

        metadata.posters.append(ArtworkCandidate(url: "package"))
        XCTAssertEqual(metadata.poster(blur: .explicit)?.url, "package")
    }

    func testDownloadedArtKeepsItsRatingWhenItsAddressChanges() {
        var link = GameLink(
            metadata: LinkedMetadata(posters: [ArtworkCandidate(url: "old", rating: .explicit)]),
            posterSource: "old"
        )
        link.keepRatings()
        link.metadata = LinkedMetadata(posters: [ArtworkCandidate(url: "new", rating: .explicit)])
        XCTAssertEqual(link.posterFileRating, .explicit)
        XCTAssertNil(link.bannerFileRating)
    }

    func testBlurChoicesAreOptionalInStoredRecords() throws {
        var record = GameRecord(title: "Game", engine: .kirikiri, folderName: "Game")
        record.blurChoices = ["custom": true]
        let data = try JSONEncoder().encode(record)
        XCTAssertEqual(try JSONDecoder().decode(GameRecord.self, from: data).blurChoices, ["custom": true])

        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        fields["blurChoices"] = nil
        let older = try JSONSerialization.data(withJSONObject: fields)
        XCTAssertEqual(try JSONDecoder().decode(GameRecord.self, from: older).blurChoices, [:])
    }
}
