import Foundation
import XCTest

final class SubtitleTests: XCTestCase {
    func testExtensionsAndLimits() {
        for name in ["sub.SRT", "sub.ass", "sub.ssa", "sub.vtt", "sub.webvtt"] {
            XCTAssertTrue(SubtitleFiles.supported(name))
        }
        XCTAssertFalse(SubtitleFiles.supported("sub.zip"))
        XCTAssertFalse(SubtitleFiles.supported("movie.mkv"))
        XCTAssertFalse(SubtitleFiles.allowedSize(0))
        XCTAssertTrue(SubtitleFiles.allowedSize(Int64(SubtitleFiles.maximumBytes)))
        XCTAssertFalse(SubtitleFiles.allowedSize(Int64(SubtitleFiles.maximumBytes + 1)))
    }

    func testMatchAndLanguageHints() {
        let video = "Movie.S01E02.mkv"
        XCTAssertTrue(SubtitleFiles.matches("Movie.S01E02.srt", video: video))
        XCTAssertTrue(SubtitleFiles.matches("movie.s01e02.tel.srt", video: video))
        XCTAssertTrue(SubtitleFiles.matches("Movie.S01E02.en.forced.ass", video: video))
        XCTAssertFalse(SubtitleFiles.matches("Movie.S01E03.en.srt", video: video))
        XCTAssertFalse(SubtitleFiles.matches("Movie.S01E02.random.srt", video: video))
        XCTAssertEqual(SubtitleFiles.languageHint("Movie.S01E02.tel.srt", video: video), "te")
        XCTAssertEqual(SubtitleFiles.languageHint("Movie.S01E02.hi.srt", video: video), "hi")
        XCTAssertEqual(SubtitleFiles.languageHint("Movie.S01E02.pt-BR.srt", video: video), "pt-BR")
        XCTAssertNil(SubtitleFiles.languageHint("Movie.S01E02.forced.srt", video: video))
    }

    func testTiming() {
        XCTAssertEqual(SubtitleFiles.cueTime(source: 12, delay: 1.5), 10.5)
        XCTAssertEqual(SubtitleFiles.cueTime(source: 12, delay: -0.5), 12.5)
        XCTAssertEqual(SubtitleFiles.searchTitle("My.Movie.S01E01.mkv"), "My Movie S01E01")
    }

    func testProviderUsesFileIDAndDeduplicates() throws {
        let data = Data("""
          {"data":[{"attributes":{"language":"te","release":"Sample","hearing_impaired":false,
            "files":[{"file_id":17,"file_name":"Sample.te.srt"},{"file_id":17,"file_name":"duplicate.srt"},
                     {"file_id":18,"file_name":"Sample2.srt"}]}}]}
          """.utf8)
        let results = try OpenSubtitleClient.decodeSearch(data)
        XCTAssertEqual(results.map(\.id), [17, 18])
        XCTAssertEqual(results.first?.language, "te")
        XCTAssertEqual(results.first?.fileName, "Sample.te.srt")
    }

    func testProviderRequestKeepsCredentialsOutOfURL() throws {
        let client = OpenSubtitleClient(apiKey: "test-key", token: "test-token")
        let request = try client.request("subtitles",
            query: [URLQueryItem(name: "query", value: "Example & sample"), URLQueryItem(name: "languages", value: "hi")])
        XCTAssertEqual(request.url?.host, "api.opensubtitles.com")
        XCTAssertEqual(request.url?.scheme, "https")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Api-Key"), "test-key")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        let url = try XCTUnwrap(request.url)
        XCTAssertFalse(url.absoluteString.contains("test-key"))
        XCTAssertFalse(url.absoluteString.contains("test-token"))
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "Example & sample")
        let download = try client.request("download", body: ["file_id": 17, "sub_format": "srt"])
        XCTAssertEqual(download.httpMethod, "POST")
        let body = try XCTUnwrap(download.httpBody)
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(decoded["file_id"] as? Int, 17)
        XCTAssertEqual(decoded["sub_format"] as? String, "srt")
    }

    func testTemporarySubtitleValidation() throws {
        XCTAssertThrowsError(try SubtitleIO.temporaryFile(data: Data("sample".utf8), fileName: "movie.mkv"))
        XCTAssertThrowsError(try SubtitleIO.temporaryFile(data: Data(), fileName: "empty.srt"))
        let data = Data("1\n00:00:01,000 --> 00:00:02,000\nA test cue\n".utf8)
        let url = try SubtitleIO.temporaryFile(data: data, fileName: "A subtitle.WEBVTT")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(url.pathExtension, "vtt")
        XCTAssertEqual(try Data(contentsOf: url), data)
    }
}
