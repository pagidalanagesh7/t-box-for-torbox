import Foundation

struct OnlineSubtitle: Identifiable, Equatable {
    let id: Int
    let fileName: String
    let language: String
    let release: String
    let hearingImpaired: Bool
}

/// OpenSubtitles.com REST API v1, opt-in only. No TorBox credentials or media URLs are accepted here.
struct OpenSubtitleClient {
    private struct SearchResponse: Decodable {
        struct Item: Decodable {
            struct Attributes: Decodable {
                struct File: Decodable {
                    let file_id: Int
                    let file_name: String?
                }
                let language: String?
                let release: String?
                let hearing_impaired: Bool?
                let files: [File]
            }
            let attributes: Attributes
        }
        let data: [Item]
    }
    private struct LoginResponse: Decodable {
        let token: String
        let base_url: String?
    }
    private struct DownloadResponse: Decodable {
        let link: URL
        let file_name: String?
    }

    private let apiKey: String
    private let token: String?
    private let host: String
    static let userAgent = "T-Box v2.3.1"

    init(apiKey: String, token: String? = nil, host: String = "api.opensubtitles.com") {
        self.apiKey = apiKey
        self.token = token
        self.host = host
    }

    func request(_ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil) throws -> URLRequest {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !apiKey.contains(where: { $0.isNewline }) else { throw SubtitleIOError.credentials }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/api/v1/" + path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw SubtitleIOError.badURL }
        var request = URLRequest(url: url)
        request.setValue(apiKey, forHTTPHeaderField: "Api-Key")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    private func json<T: Decodable>(_ type: T.Type, request: URLRequest) async throws -> T {
        let data = try await SubtitleIO.fetch(request, authenticatedHost: host)
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw SubtitleIOError.invalidData }
    }

    func login(username: String, password: String) async throws -> OpenSubtitleClient {
        guard !username.isEmpty, !password.isEmpty else { throw SubtitleIOError.credentials }
        let response = try await json(LoginResponse.self, request: request("login", body: ["username": username, "password": password]))
        guard !response.token.isEmpty, !response.token.contains(where: { $0.isNewline }) else { throw SubtitleIOError.invalidData }
        // VIP accounts can receive a different official API host. Never forward credentials elsewhere.
        let value = response.base_url ?? host
        let url = URL(string: value.contains("://") ? value : "https://" + value)
        guard let newHost = url?.host?.lowercased(), url?.scheme == "https",
              url?.user == nil, url?.password == nil, url?.port == nil || url?.port == 443,
              newHost == "opensubtitles.com" || newHost.hasSuffix(".opensubtitles.com") else { throw SubtitleIOError.badURL }
        return OpenSubtitleClient(apiKey: apiKey, token: response.token, host: newHost)
    }

    func search(query: String, language: String) async throws -> [OnlineSubtitle] {
        let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }
        var parameters = [URLQueryItem(name: "query", value: String(cleaned.prefix(200)))]
        if !language.isEmpty { parameters.append(URLQueryItem(name: "languages", value: language.lowercased())) }
        let data = try await SubtitleIO.fetch(request("subtitles", query: parameters), authenticatedHost: host)
        return try Self.decodeSearch(data)
    }

    static func decodeSearch(_ data: Data) throws -> [OnlineSubtitle] {
        let response = try JSONDecoder().decode(SearchResponse.self, from: data)
        var ids = Set<Int>()
        return response.data.flatMap { item in
            item.attributes.files.compactMap { file -> OnlineSubtitle? in
                guard file.file_id > 0, ids.insert(file.file_id).inserted else { return nil }
                return OnlineSubtitle(id: file.file_id, fileName: file.file_name ?? "Subtitle",
                                      language: item.attributes.language ?? "und",
                                      release: item.attributes.release ?? "",
                                      hearingImpaired: item.attributes.hearing_impaired ?? false)
            }
        }
    }

    func download(_ subtitle: OnlineSubtitle) async throws -> Data {
        // The API wants file_id, not the parent subtitle_id. Ask for plain SRT, not ZIP.
        let response = try await json(DownloadResponse.self, request: request("download", body: ["file_id": subtitle.id, "sub_format": "srt"]))
        var download = URLRequest(url: response.link)
        download.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        // The temporary download URL receives no API key, login token or TorBox header.
        return try await SubtitleIO.fetch(download)
    }
}
