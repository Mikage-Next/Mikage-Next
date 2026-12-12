import XCTest
@testable import VNCore

final class MetadataTests: XCTestCase {
    // MARK: Search text

    func testFolderNameNoiseIsRemovedFromSearchText() {
        XCTAssertEqual(MatchFinder.searchText(fromFolderName: "[汉化版] 夏影回廊 Ver1.02"), "夏影回廊")
        XCTAssertEqual(MatchFinder.searchText(fromFolderName: "【某汉化组】サマーポケッツ(v1.2.3)"), "サマーポケッツ")
        XCTAssertEqual(MatchFinder.searchText(fromFolderName: "Summer_Pockets_v1.0.2"), "Summer Pockets")
        XCTAssertEqual(MatchFinder.searchText(fromFolderName: "千恋万花 简体中文版"), "千恋万花")
    }

    func testTitlesThatMerelyContainVersionLettersSurvive() {
        XCTAssertEqual(MatchFinder.searchText(fromFolderName: "Forever 7"), "Forever 7")
        XCTAssertEqual(MatchFinder.searchText(fromFolderName: "[汉化版]"), "[汉化版]")
    }

    // MARK: Candidates

    func testResultsForTheSameWorkArePairedAcrossServices() {
        let vndb = [
            VNDBVisualNovel(id: "v1", title: "Natsukage Kairou", alttitle: "夏影回廊", released: "2019-08-23"),
            VNDBVisualNovel(id: "v2", title: "Natsukage Kairou FD", alttitle: "夏影回廊 FD", released: "2021-03-01")
        ]
        let bangumi = [
            BangumiSubject(id: 30, name: "夏影", date: "2015-01-01"),
            BangumiSubject(id: 10, name: "夏影回廊", nameCN: "夏影回廊", date: "2019-08-23")
        ]

        let candidates = MatchFinder.candidates(query: "夏影回廊", vndb: vndb, bangumi: bangumi)

        XCTAssertEqual(candidates.count, 3)
        XCTAssertEqual(candidates[0].vndb?.id, "v1")
        XCTAssertEqual(candidates[0].bangumi?.id, 10)
        XCTAssertTrue(MatchFinder.isConfident(candidates[0]))
        XCTAssertTrue(candidates.contains { $0.vndb?.id == "v2" && $0.bangumi == nil })
        XCTAssertTrue(candidates.contains { $0.bangumi?.id == 30 && $0.vndb == nil })
    }

    func testDistantReleaseYearsKeepSameNamedWorksApart() {
        let vndb = [VNDBVisualNovel(id: "v1", title: "Kanon", released: "1999-06-04")]
        let bangumi = [BangumiSubject(id: 5, name: "Kanon", date: "2006-10-05")]

        let candidates = MatchFinder.candidates(query: "Kanon", vndb: vndb, bangumi: bangumi)

        XCTAssertEqual(candidates.count, 2)
    }

    func testSimilarityIgnoresCaseWidthAndPunctuation() {
        XCTAssertEqual(MatchFinder.similarity(MatchFinder.key("Summer Pockets!"), MatchFinder.key("ｓｕｍｍｅｒ　ｐｏｃｋｅｔｓ")), 1)
        XCTAssertLessThan(MatchFinder.similarity(MatchFinder.key("Kanon"), MatchFinder.key("Clannad")), 0.3)
    }

    // MARK: Decoding

    func testVNDBResponseDecodes() throws {
        let json = """
        {"results":[{"id":"v17","title":"Ever17 -the out of infinity-","alttitle":"Ever17 -the out of infinity-",
        "titles":[{"lang":"ja","title":"Ever17","latin":null,"main":true},{"lang":"zh-Hans","title":"秋之回忆外传","latin":null,"main":false}],
        "released":"2002-08-29","description":"A [url=/c1]story[/url] set underwater.[spoiler]Twist[/spoiler]",
        "image":{"url":"https://t.vndb.org/cv/1.jpg","sexual":0,"violence":0,"dims":[256,363]},
        "screenshots":[{"url":"https://t.vndb.org/sf/1.jpg","sexual":1.6,"violence":0,"dims":[800,600]},
                       {"url":"https://t.vndb.org/sf/2.jpg","sexual":0,"violence":0,"dims":[800,600]}],
        "developers":[{"name":"KID","original":null}],
        "tags":[{"name":"Spoiler","rating":3,"spoiler":2},{"name":"Mystery","rating":2.8,"spoiler":0},{"name":"Sci-fi","rating":2.9,"spoiler":0}]}],
        "more":false}
        """
        struct Results: Decodable { var results: [VNDBVisualNovel] }
        let novel = try XCTUnwrap(JSONDecoder().decode(Results.self, from: Data(json.utf8)).results.first)

        XCTAssertEqual(novel.plainDescription, "A story set underwater.")
        XCTAssertEqual(novel.topTags(limit: 5), ["Sci-fi", "Mystery"])
        XCTAssertEqual(novel.developerNames, "KID")
        XCTAssertEqual(novel.title(inLanguagePrefix: "zh"), "秋之回忆外传")

        let metadata = LinkedMetadata.merged(vndb: novel, bangumi: nil)
        XCTAssertEqual(metadata.banner(hidingSensitive: true)?.url, "https://t.vndb.org/sf/2.jpg")
        XCTAssertEqual(metadata.banner(hidingSensitive: false)?.url, "https://t.vndb.org/sf/1.jpg")
        XCTAssertEqual(metadata.released, "2002-08-29")
        XCTAssertEqual(metadata.synopsisSource, .vndb)
    }

    func testCommunityRatingsFromBothServices() throws {
        let subject = try JSONDecoder().decode(BangumiSubject.self, from: Data(#"""
        {"id":12,"name":"夏影回廊","rating":{"rank":812,"total":2316,"count":{"8":900},"score":7.6}}
        """#.utf8))
        struct Results: Decodable { var results: [VNDBVisualNovel] }
        let novel = try XCTUnwrap(JSONDecoder().decode(Results.self, from: Data(#"""
        {"results":[{"id":"v1","title":"Natsukage","rating":78.4,"votecount":1048}],"more":false}
        """#.utf8)).results.first)

        let metadata = LinkedMetadata.merged(vndb: novel, bangumi: subject, vndbRank: 640)
        XCTAssertEqual(metadata.bangumiRating, CommunityRating(score: 7.6, votes: 2316, rank: 812))
        XCTAssertEqual(metadata.vndbRating?.votes, 1048)
        XCTAssertEqual(metadata.vndbRating?.rank, 640)
        XCTAssertEqual(try XCTUnwrap(metadata.vndbRating?.score), 7.84, accuracy: 0.001)

        // Unranked and unrated entries show no card.
        let unranked = BangumiSubject(id: 1, name: "New", rating: .init(rank: 0, total: 3, score: 6.0))
        XCTAssertNil(unranked.communityRating?.rank)
        XCTAssertNil(BangumiSubject(id: 2, name: "Unrated", rating: .init(rank: 0, total: 0, score: 0)).communityRating)
        XCTAssertNil(VNDBVisualNovel(id: "v2", title: "Unrated").communityRating(rank: nil))

        let decoded = try JSONDecoder().decode(LinkedMetadata.self, from: JSONEncoder().encode(metadata))
        XCTAssertEqual(decoded, metadata)
    }

    func testBangumiSubjectDecodesBothInfoboxShapes() throws {
        let json = """
        {"id":12,"name":"夏影回廊","name_cn":"夏影回廊","date":"2019-08-23","summary":"暑假回到海边小镇。",
        "images":{"large":"http://lain.bgm.tv/pic/cover/l/1.jpg","common":"https://lain.bgm.tv/pic/cover/c/1.jpg","medium":"https://lain.bgm.tv/pic/cover/m/1.jpg"},
        "tags":[{"name":"夏日","count":10},{"name":"纯爱","count":30}],
        "infobox":[{"key":"开发","value":"Lumina Works"},{"key":"别名","value":[{"v":"Natsukage"},{"k":"en","v":"Summer Corridor"}]}],
        "nsfw":false}
        """
        let subject = try JSONDecoder().decode(BangumiSubject.self, from: Data(json.utf8))

        XCTAssertEqual(subject.posterURL, "https://lain.bgm.tv/pic/cover/l/1.jpg")
        XCTAssertEqual(subject.topTags(limit: 1), ["纯爱"])
        XCTAssertEqual(subject.infoboxValue(for: ["开发"]), "Lumina Works")
        XCTAssertEqual(subject.infoboxValue(for: ["别名"]), "Natsukage, Summer Corridor")

        let metadata = LinkedMetadata.merged(vndb: nil, bangumi: subject)
        XCTAssertEqual(metadata.chineseTitle, "夏影回廊")
        XCTAssertEqual(metadata.developer, "Lumina Works")
        XCTAssertEqual(metadata.synopsisSource, .bangumi)
        XCTAssertEqual(metadata.releaseYear, "2019")
    }

    // MARK: List updates

    func testVNDBPatchSetsOneStatusLabelAndScalesTheVote() {
        let entry = ListEntry(status: .finished, rating: 8, comment: "Good")
        let body = VNDBClient.listPatch(for: entry, includeRating: true, includeDates: false)

        XCTAssertEqual(body["labels_set"] as? [Int], [2])
        XCTAssertEqual(body["labels_unset"] as? [Int], [1, 3, 4, 5])
        XCTAssertEqual(body["vote"] as? Int, 80)
        XCTAssertEqual(body["notes"] as? String, "Good")
        XCTAssertNil(body["started"])
    }

    func testVNDBPatchClearsFieldsExplicitly() {
        let body = VNDBClient.listPatch(for: ListEntry(), includeRating: true, includeDates: true)

        XCTAssertNil(body["labels_set"])
        XCTAssertEqual(body["labels_unset"] as? [Int], [1, 2, 3, 4, 5])
        XCTAssertTrue(body["vote"] is NSNull)
        XCTAssertTrue(body["started"] is NSNull)
    }

    func testBangumiCollectionNeedsAStatus() {
        XCTAssertNil(BangumiClient.collectionBody(for: ListEntry(rating: 7), includeRating: true))
        let body = BangumiClient.collectionBody(for: ListEntry(status: .playing), includeRating: false)
        XCTAssertEqual(body?["type"] as? Int, 3)
        XCTAssertNil(body?["rate"])
    }

    func testRatingsAreClampedToTheSharedScale() {
        XCTAssertEqual(ListEntry(rating: 0).rating, 1)
        XCTAssertEqual(ListEntry(rating: 14).rating, 10)
    }

    // MARK: Library

    func testRecordsWithoutLinkFieldsStillDecode() throws {
        let json = """
        {"id":"\(UUID().uuidString)","title":"Old","engine":"kirikiri","folderName":"Old",
        "byteCount":0,"addedAt":0,"playTime":0,"availability":{"ready":{}}}
        """
        let record = try JSONDecoder().decode(GameRecord.self, from: Data(json.utf8))

        XCTAssertNil(record.link)
        XCTAssertTrue(record.listEntry.isEmpty)
    }

    func testScanKeepsLinkAndListEntry() throws {
        let sandbox = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let repository = LibraryRepository(
            documentsRoot: sandbox.appendingPathComponent("Documents"),
            metadataRoot: sandbox.appendingPathComponent("Support")
        )
        try repository.ensureStructure()
        let folder = repository.gamesRoot.appendingPathComponent("Game")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("// sample".utf8).write(to: folder.appendingPathComponent("startup.tjs"))
        let game = try XCTUnwrap(repository.scan().active.first)

        try repository.update(game.id) {
            $0.link = GameLink(vndbID: "v1", metadata: LinkedMetadata(originalTitle: "Game"))
            $0.listEntry = ListEntry(status: .playing, rating: 9)
        }
        let rescanned = try XCTUnwrap(repository.scan().active.first)

        XCTAssertEqual(rescanned.link?.vndbID, "v1")
        XCTAssertEqual(rescanned.listEntry.status, .playing)
        XCTAssertEqual(rescanned.listEntry.rating, 9)
    }

    func testBangumiFormhashComesFromSignedInLinks() {
        let subject = #"<a href="/subject/123/remove?gh=abc123" class="l">删除</a><a href="/logout/zzz999">登出</a>"#
        XCTAssertEqual(BangumiWeb.formhash(in: subject, subjectID: 123), "abc123")
        XCTAssertEqual(BangumiWeb.formhash(in: subject, subjectID: 456), "zzz999")
        let signedOut = #"<form action="/FollowTheRabbit"><input type="hidden" name="formhash" value="f00"/></form>"#
        XCTAssertNil(BangumiWeb.formhash(in: signedOut))
    }

    func testBangumiRemoveURLCarriesTheFormhash() {
        XCTAssertEqual(
            BangumiWeb.removeURL(subjectID: 42, formhash: "abc").absoluteString,
            "https://bgm.tv/subject/42/remove?gh=abc"
        )
    }

    func testCardArtPrefersSixteenByNineThenFourByThree() {
        var metadata = LinkedMetadata(fetchedAt: Date())
        metadata.posters = [ArtworkCandidate(url: "poster", sensitive: false, aspectRatio: 0.7)]
        metadata.screenshots = [
            ArtworkCandidate(url: "four-three", sensitive: false, aspectRatio: 800.0 / 600.0),
            ArtworkCandidate(url: "nsfw-wide", sensitive: true, aspectRatio: 1280.0 / 720.0),
            ArtworkCandidate(url: "wide", sensitive: false, aspectRatio: 1920.0 / 1080.0),
        ]
        XCTAssertEqual(
            metadata.cardArt(hidingSensitive: false).map(\.url),
            ["nsfw-wide", "wide", "four-three", "poster"]
        )
        XCTAssertEqual(metadata.cardArt(hidingSensitive: true).map(\.url), ["wide", "four-three", "poster"])
        XCTAssertEqual(metadata.banner(hidingSensitive: true)?.url, "wide")
        metadata.screenshots = []
        XCTAssertNil(metadata.banner(hidingSensitive: true))
    }

    private let bangumiApp = BangumiAppCredentials(clientID: "bgm123", clientSecret: "s3cret", redirectURI: "mikage://bangumi/callback")

    func testBangumiAuthorizeStepsMatchTheWebsiteForm() throws {
        let url = BangumiOAuth.authorizeURL(bangumiApp)
        XCTAssertEqual(url.host, "bgm.tv")
        XCTAssertEqual(url.path, "/oauth/authorize")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(query.first { $0.name == "client_id" }?.value, "bgm123")
        XCTAssertEqual(query.first { $0.name == "response_type" }?.value, "code")
        let form = String(decoding: BangumiOAuth.authorizeForm(formhash: "abc", app: bangumiApp), as: UTF8.self)
        XCTAssertEqual(form, "formhash=abc&redirect_uri=&client_id=bgm123&submit=%E6%8E%88%E6%9D%83")
        XCTAssertEqual(BangumiOAuth.code(fromRedirect: "mikage://bangumi/callback?code=c0de&state="), "c0de")
        XCTAssertNil(BangumiOAuth.code(fromRedirect: "https://bgm.tv/login"))
    }

    func testBangumiTokenRequestsCarryTheGrant() throws {
        let exchange = BangumiOAuth.tokenRequest(code: "c0de", app: bangumiApp)
        XCTAssertEqual(exchange.httpMethod, "POST")
        XCTAssertEqual(exchange.url, BangumiOAuth.tokenURL)
        let body = String(decoding: exchange.httpBody ?? Data(), as: UTF8.self)
        XCTAssertTrue(body.contains("grant_type=authorization_code"))
        XCTAssertTrue(body.contains("code=c0de"))
        XCTAssertTrue(body.contains("redirect_uri=mikage%3A%2F%2Fbangumi%2Fcallback"))
        let refresh = String(decoding: BangumiOAuth.refreshRequest(refreshToken: "r1", app: bangumiApp).httpBody ?? Data(), as: UTF8.self)
        XCTAssertTrue(refresh.contains("grant_type=refresh_token"))
        XCTAssertTrue(refresh.contains("refresh_token=r1"))
        XCTAssertTrue(refresh.contains("client_secret=s3cret"))
    }

    func testBangumiTokenDecodesAndRoundTrips() throws {
        let json = #"{"access_token":"a1","expires_in":604800,"token_type":"Bearer","scope":null,"refresh_token":"r1","user_id":"42"}"#
        let now = Date(timeIntervalSince1970: 1_000_000)
        let token = try BangumiOAuth.token(from: Data(json.utf8), receivedAt: now)
        XCTAssertEqual(token.accessToken, "a1")
        XCTAssertEqual(token.refreshToken, "r1")
        XCTAssertEqual(token.userID, 42)
        XCTAssertEqual(token.expiresAt, now.addingTimeInterval(604_800))
        XCTAssertFalse(token.needsRefresh(now: now))
        XCTAssertTrue(token.needsRefresh(now: now.addingTimeInterval(6.5 * 24 * 60 * 60)))
        XCTAssertEqual(BangumiToken(stored: token.stored), token)
        XCTAssertNil(BangumiToken(stored: "plainPersonalToken"))
        XCTAssertThrowsError(try BangumiOAuth.token(from: Data(#"{"error":"invalid_grant"}"#.utf8)))
    }

    func testBangumiAuthorizeFormhashComesFromTheApprovalForm() {
        let approval = #"<form method="post" action="/oauth/authorize?client_id=bgm1"><input type="hidden" name="formhash" value="9f8e7d" /><input type="submit" name="submit" value="授权" /></form>"#
        XCTAssertEqual(BangumiWeb.authorizeFormhash(in: approval), "9f8e7d")
        let reversed = #"<input value='abc1' type='hidden' name='formhash'>"#
        XCTAssertEqual(BangumiWeb.authorizeFormhash(in: reversed), "abc1")
        let signIn = #"<form action="/FollowTheRabbit" method="post"><input type="hidden" name="formhash" value="f00"></form>"#
        XCTAssertNil(BangumiWeb.authorizeFormhash(in: signIn))
    }

    func testBangumiSignInFormAndErrors() {
        let login = #"<form id="loginForm" action="/FollowTheRabbit" method="post"><input type="hidden" name="formhash" value="a1b2c3"><input type="text" name="email"></form>"#
        XCTAssertEqual(BangumiWeb.signInFormhash(in: login), "a1b2c3")
        let fields = BangumiWeb.signInForm(formhash: "a1b2c3", email: "me@example.com", password: "p w", captcha: "abcd")
        XCTAssertEqual(fields.map(\.0), ["formhash", "referer", "dreferer", "email", "password", "captcha_challenge_field", "loginsubmit"])
        XCTAssertEqual(
            String(decoding: BangumiOAuth.formBody(fields), as: UTF8.self),
            "formhash=a1b2c3&referer=&dreferer=&email=me%40example.com&password=p%20w&captcha_challenge_field=abcd&loginsubmit=%E7%99%BB%E5%BD%95"
        )
        let refused = #"<div id="colunmNotice"><div class="message"><h2>出错了</h2><div class="text"> 验证码错误 <br/>请重试 </div></div></div>"#
        XCTAssertEqual(BangumiWeb.signInError(in: refused), "验证码错误 请重试")
        XCTAssertNil(BangumiWeb.signInError(in: "<html></html>"))
    }

    func testVNDBCoverLeadsAndOnlyExplicitArtIsSensitive() throws {
        let novel = VNDBVisualNovel(
            id: "v1",
            title: "Title",
            image: .init(url: "https://t.vndb.org/cv/1.jpg", sexual: 1.0, violence: 0, dims: [256, 363])
        )
        let subject = BangumiSubject(id: 2, name: "Title", images: .init(large: "https://lain.bgm.tv/l/2.jpg"), nsfw: true)
        let metadata = LinkedMetadata.merged(vndb: novel, bangumi: subject)
        XCTAssertEqual(metadata.posters.map(\.url), ["https://t.vndb.org/cv/1.jpg", "https://lain.bgm.tv/l/2.jpg"])
        XCTAssertEqual(metadata.poster(hidingSensitive: true)?.url, "https://t.vndb.org/cv/1.jpg")
        XCTAssertFalse(metadata.isStale)
        let old = try JSONDecoder().decode(LinkedMetadata.self, from: Data(#"{"tags":[],"posters":[],"screenshots":[]}"#.utf8))
        XCTAssertTrue(old.isStale)
    }

    func testBangumiSubjectFindsItsVNDBEntry() throws {
        let json = #"""
        {"id":5,"name":"天使☆騒々 RE-BOOT!","name_cn":"天使☆骚骚","nsfw":true,
         "infobox":[{"key":"别名","value":[{"v":"Tenshi Souzou RE-BOOT!"}]},
                    {"key":"链接","value":[{"k":"官网","v":"https://yuzu-soft.com"},{"k":"VNDB","v":"https://vndb.org/v21852"}]}]}
        """#
        let subject = try JSONDecoder().decode(BangumiSubject.self, from: Data(json.utf8))
        XCTAssertEqual(subject.vndbID, "v21852")
        XCTAssertEqual(subject.searchTitles, ["天使☆騒々 RE-BOOT!", "天使☆骚骚", "Tenshi Souzou RE-BOOT!"])
        let bare = BangumiSubject(id: 6, name: "X", infobox: [.init(key: "VNDB", values: ["12"])])
        XCTAssertEqual(bare.vndbID, "v12")
        XCTAssertNil(BangumiSubject(id: 7, name: "Y").vndbID)
    }

    // MARK: NextMoe

    private func nextmoeWork(_ json: String) throws -> NextMoeWork {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(NextMoeWork.self, from: Data(json.utf8))
    }

    func testNextMoeWorkDecodesAndFillsTheExtraDetails() throws {
        let work = try nextmoeWork("""
        {"object":"work","id":"11432","display_name":"ふぇいばりっと Sweet！","latin":null,
        "localized":{"zh-Hans":{"value":"最爱 Sweet！","is_machine":true}},
        "claim":{"site":"kungal","site_work_id":"11432","state":"live"},
        "refs":[{"source":"bangumi","external_id":"14383"},{"source":"dlsite","external_id":"VJ005336"},
        {"source":"erogamescape","external_id":"13432"},{"source":"vndb","external_id":"r8043"},
        {"source":"vndb","external_id":"v4145"}],
        "ratings":[{"source":"vndb","score":7.12,"vote_count":16,"rank":null},
        {"source":"dlsite","score":4.01,"vote_count":124,"rank":null},
        {"source":"erogamescape","score":64,"vote_count":34,"rank":null},
        {"source":"nextmoe","score":8.5,"vote_count":0,"rank":null}],
        "playtimes":[{"source":"vndb","minutes":900,"vote_count":1},{"source":"erogamescape","minutes":240,"vote_count":0}],
        "links":[{"source":"official_site","url":"https://example.com/sweet/index.html","is_identity":false},
        {"source":"official_site","url":"https://example.com","is_identity":false}]}
        """)

        XCTAssertEqual(work.vndbID, "v4145")
        XCTAssertEqual(work.bangumiIDs, [14383])
        XCTAssertNil(work.chineseTitle, "machine translations are skipped")
        XCTAssertEqual(work.officialSite, "https://example.com")

        var metadata = LinkedMetadata(chineseTitle: nil)
        metadata.apply(nextmoe: work)
        XCTAssertEqual(metadata.egsRating?.score ?? 0, 6.4, accuracy: 0.001)
        XCTAssertEqual(metadata.dlsiteRating?.score ?? 0, 8.02, accuracy: 0.001)
        XCTAssertNil(metadata.nextmoeRating, "a rating without votes is left out")
        XCTAssertNil(metadata.chineseTitle)
        XCTAssertEqual(metadata.typicalLength?.source, "vndb")
        XCTAssertEqual(metadata.egsURL?.absoluteString, "https://erogamescape.dyndns.org/~ap2/ero/toukei_kaiseki/game.php?game=13432")
        XCTAssertEqual(metadata.dlsiteURL?.absoluteString, "https://www.dlsite.com/pro/work/=/product_id/VJ005336.html")
        XCTAssertEqual(metadata.nextmoeURL?.absoluteString, "https://www.kungal.com/galgame/11432")
    }

    func testNextMoeChineseTitleFillsInOnlyWhenMissing() {
        let work = NextMoeWork(
            id: "1", displayName: "サマーポケッツ",
            localized: ["zh-Hans": .init(value: "夏日口袋", isMachine: false)]
        )
        var missing = LinkedMetadata()
        missing.apply(nextmoe: work)
        XCTAssertEqual(missing.chineseTitle, "夏日口袋")

        var present = LinkedMetadata(chineseTitle: "夏日口袋 Reflection Blue")
        present.apply(nextmoe: work)
        XCTAssertEqual(present.chineseTitle, "夏日口袋 Reflection Blue")
    }

    func testAlignedIDsPairEntriesWhoseTitlesDiffer() {
        let vndb = [VNDBVisualNovel(id: "v1", title: "Natsukage Kairou", alttitle: "夏影回廊", released: "2019-08-23")]
        let bangumi = [
            // Same title, but NextMoe says it is another work.
            BangumiSubject(id: 11, name: "夏影回廊", date: "2019-08-23"),
            BangumiSubject(id: 10, name: "なつかげ", nameCN: "夏日回廊", date: "2019-08-23")
        ]
        let aligned = [NextMoeAlignment(workID: "7", vndbID: "v1", bangumiIDs: [10])]

        let candidates = MatchFinder.candidates(query: "夏影回廊", vndb: vndb, bangumi: bangumi, aligned: aligned)

        let paired = candidates.first { $0.vndb?.id == "v1" }
        XCTAssertEqual(paired?.bangumi?.id, 10)
        XCTAssertTrue(paired?.idsAligned ?? false)
        XCTAssertEqual(paired?.nextmoe?.workID, "7")
        XCTAssertTrue(candidates.contains { $0.bangumi?.id == 11 && $0.vndb == nil && !$0.idsAligned })
    }

    func testTitlePairsAreNotMarkedAligned() {
        let vndb = [VNDBVisualNovel(id: "v1", title: "Natsukage Kairou", alttitle: "夏影回廊", released: "2019-08-23")]
        let bangumi = [BangumiSubject(id: 10, name: "夏影回廊", date: "2019-08-23")]

        let candidates = MatchFinder.candidates(query: "夏影回廊", vndb: vndb, bangumi: bangumi)

        XCTAssertEqual(candidates.first?.bangumi?.id, 10)
        XCTAssertFalse(candidates.first?.idsAligned ?? true)
    }

    func testDetailsSavedBeforeNextMoeAreFetchedAgain() throws {
        let data = Data(#"{"tags":[],"posters":[],"screenshots":[],"format":3}"#.utf8)
        let metadata = try JSONDecoder().decode(LinkedMetadata.self, from: data)
        XCTAssertTrue(metadata.isStale)
        XCTAssertTrue(metadata.lengths.isEmpty)
        XCTAssertNil(metadata.egsRating)
    }

    func testNextMoeBannerLeadsCardArtButAIRedrawsAreOnlyListed() {
        let screenshot = ArtworkCandidate(url: "shot", sensitive: false, aspectRatio: 16.0 / 9.0)
        var metadata = LinkedMetadata(screenshots: [screenshot])
        metadata.apply(nextmoe: NextMoeWork(
            id: "1", displayName: "X",
            cover: .init(url: "ai-cover", width: 720, height: 1080, sexual: "safe", source: "ai_redraw"),
            banner: .init(url: "key-art", width: 1920, height: 740, sexual: "safe", source: "vndb")
        ))
        XCTAssertEqual(metadata.banner(hidingSensitive: true)?.url, "key-art")
        XCTAssertEqual(metadata.nextmoeCover?.isAIRedraw, true)
        XCTAssertTrue(metadata.cardArt(hidingSensitive: true).contains { $0.url == "ai-cover" })

        metadata.nextmoeBanner?.aiRedraw = true
        XCTAssertEqual(metadata.banner(hidingSensitive: true)?.url, "shot")
    }

    func testNextMoeCopyOfTheVNDBCoverReplacesItsAddress() {
        let vndbCover = ArtworkCandidate(url: "https://t.vndb.org/cv/1.jpg", sensitive: true, aspectRatio: 0.7)
        var metadata = LinkedMetadata(posters: [vndbCover])
        metadata.apply(nextmoe: NextMoeWork(
            id: "1", displayName: "X",
            cover: .init(url: "copy", width: 600, height: 900, sexual: "safe", source: "vndb")
        ))
        XCTAssertNil(metadata.nextmoeCover)
        XCTAssertEqual(metadata.posters.first?.url, "copy")
        XCTAssertEqual(metadata.posters.first?.sensitive, true, "VNDB's own sensitivity rating stays")
    }

    // MARK: NextMoe first

    /// Trimmed from api.nextmoe.dev/v2/catalog/works/180?view=full.
    private let fullWork = """
    {"object":"work","id":"180","display_name":"エバー・セブンティーン","latin":null,"olang":"ja",
    "localized":{"en":{"value":"Ever17 -the out of infinity-","is_machine":false},
    "zh-Hans":{"value":"时空轮回","is_machine":false}},
    "release_date":"2002-08-29",
    "cover":{"url":"https://image.example/vndb-cover.webp","width":762,"height":1080,"sexual":"safe","source":"vndb"},
    "banner":{"url":"https://image.example/banner.webp","width":730,"height":400,"sexual":"safe","source":"vndb"},
    "claim":{"site":"kungal","site_work_id":"180","state":"live"},
    "refs":[{"source":"bangumi","external_id":"1126"},{"source":"vndb","external_id":"r2408"},{"source":"vndb","external_id":"v17"}],
    "ratings":[{"source":"vndb","score":8.45,"vote_count":8858,"rank":null},
    {"source":"bangumi","score":9,"vote_count":10096,"rank":7}],
    "tags":[{"id":null,"display_name":"KID","source":"bangumi","tier":null,"spoiler":"none","is_sexual":false},
    {"id":"88","display_name":"悬疑","source":"bangumi","tier":"core","spoiler":"none","is_sexual":false},
    {"id":"9","display_name":"监禁","source":"vndb","tier":"core","spoiler":"none","is_sexual":false}],
    "intros":[{"lang":"en","value":"Ever17 is the tale of seven individuals.","is_machine":false,"source":"curated"},
    {"lang":"zh-Hans","value":"infinity系列第二部","is_machine":false,"source":"bangumi"}],
    "companies":[{"object":"company","id":"39876","display_name":"Electronic Arts","attribution_role":"publisher"},
    {"object":"company","id":"5","display_name":"KID","attribution_role":"developer"}],
    "covers":[{"id":"1","cover_kind":"main","url":"https://image.example/bangumi-cover.webp","width":500,"height":709,"sexual":"suggestive","source":"bangumi"},
    {"id":"2","cover_kind":"main","url":"https://image.example/vndb-main.webp","width":256,"height":360,"sexual":"safe","source":"vndb"}],
    "links":[{"source":"official_site","url":"https://example.com/ever17","is_identity":false}],
    "playtimes":[{"source":"vndb","minutes":1984,"vote_count":206}]}
    """

    func testNextMoeFullWorkFillsEveryDetailOnItsOwn() throws {
        let work = try nextmoeWork(fullWork)
        XCTAssertTrue(work.hasDetails)

        var metadata = LinkedMetadata()
        metadata.overlay(nextmoe: work)

        XCTAssertTrue(metadata.isComplete)
        XCTAssertEqual(metadata.originalTitle, "エバー・セブンティーン")
        XCTAssertEqual(metadata.romanizedTitle, "Ever17 -the out of infinity-")
        XCTAssertEqual(metadata.chineseTitle, "时空轮回")
        XCTAssertEqual(metadata.developer, "KID")
        XCTAssertEqual(metadata.released, "2002-08-29")
        XCTAssertEqual(metadata.synopsis, "infinity系列第二部")
        XCTAssertEqual(metadata.synopsisSource, .bangumi)
        XCTAssertEqual(metadata.tags, ["KID", "悬疑"])
        XCTAssertEqual(metadata.posters.map(\.url), ["https://image.example/vndb-cover.webp", "https://image.example/bangumi-cover.webp"])
        XCTAssertEqual(metadata.posters.last?.sensitive, false)
        XCTAssertEqual(metadata.bangumiRating, CommunityRating(score: 9, votes: 10096, rank: 7))
        XCTAssertEqual(metadata.vndbRating?.score ?? 0, 8.45, accuracy: 0.001)
        XCTAssertEqual(metadata.officialSite, "https://example.com/ever17")
        XCTAssertEqual(metadata.banner(hidingSensitive: true)?.url, "https://image.example/banner.webp")
        XCTAssertEqual(metadata.format, LinkedMetadata.currentFormat)
    }

    func testNextMoeOverlayKeepsTitlesScreenshotsAndVNDBRank() throws {
        let screenshot = ArtworkCandidate(url: "https://t.vndb.org/sf/1.jpg", sensitive: false, aspectRatio: 4.0 / 3.0)
        var metadata = LinkedMetadata(
            originalTitle: "Ever17", chineseTitle: "秋之回忆外传",
            posters: [ArtworkCandidate(url: "https://t.vndb.org/cv/1.jpg", sensitive: true)],
            screenshots: [screenshot],
            vndbRating: CommunityRating(score: 8.4, votes: 8000, rank: 12),
            officialSite: "https://kept.example"
        )
        var work = try nextmoeWork(fullWork)
        work.links = nil
        work.covers = nil

        metadata.overlay(nextmoe: work)
        metadata.overlay(nextmoe: work)

        XCTAssertEqual(metadata.originalTitle, "Ever17")
        XCTAssertEqual(metadata.chineseTitle, "秋之回忆外传")
        XCTAssertEqual(metadata.screenshots, [screenshot])
        XCTAssertEqual(metadata.vndbRating?.rank, 12)
        XCTAssertEqual(metadata.vndbRating?.votes, 8858)
        XCTAssertEqual(metadata.officialSite, "https://kept.example", "lookups of many works carry no links")
        XCTAssertEqual(metadata.posters.map(\.url), ["https://image.example/vndb-cover.webp"], "NextMoe's copy replaces VNDB's address once")
        XCTAssertEqual(metadata.posters.first?.sensitive, true)
    }

    func testNextMoeWorkWithoutDetailsIsNotComplete() throws {
        let work = NextMoeWork(id: "1", displayName: "X")
        XCTAssertFalse(work.hasDetails)
        var metadata = LinkedMetadata()
        metadata.overlay(nextmoe: work)
        XCTAssertFalse(metadata.isComplete)
    }

    func testNextMoeTagsFallBackToVNDBCoreTagsWithoutSpoilers() {
        let work = NextMoeWork(id: "1", displayName: "X", tags: [
            .init(displayName: "Twist", source: "vndb", tier: "core", spoiler: "major", isSexual: false),
            .init(displayName: "Mystery", source: "vndb", tier: "core", spoiler: "none", isSexual: false),
            .init(displayName: "Minor", source: "vndb", tier: "longtail", spoiler: "none", isSexual: false)
        ])
        XCTAssertEqual(work.topTags(limit: 6), ["Mystery"])
    }
}
