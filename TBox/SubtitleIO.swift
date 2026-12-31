import Foundation

/// A subtitle already in the user's TorBox download. Resolve its short-lived URL only on selection.
struct CloudSubtitleSource: Identifiable {
    let id: Int
    let name: String
    let language: String?
    let resolve: @MainActor () async throws -> URL
}

enum SubtitleIOError: LocalizedError {
    case unsupported, tooLarge, badURL, badResponse(Int), invalidData, credentials

    var errorDescription: String? {
        switch self {
        case .unsupported: return subtitleL("Formato de subtítulo no compatible")
        case .tooLarge: return subtitleL("El subtítulo debe ocupar entre 1 byte y 4 MB")
        case .badURL: return subtitleL("Enlace de subtítulo no válido")
        case .badResponse(let status): return String(format: subtitleL("El servicio respondió con HTTP %d"), status)
        case .invalidData: return subtitleL("No se pudo leer el subtítulo")
        case .credentials: return subtitleL("Introduce la clave API y, si inicias sesión, el usuario y la contraseña")
        }
    }
}

/// A separate, ephemeral session. Never attach TorBox credentials to a subtitle download.
enum SubtitleIO {
    static func temporaryFile(data: Data, fileName: String) throws -> URL {
        guard SubtitleFiles.supported(fileName) else { throw SubtitleIOError.unsupported }
        guard SubtitleFiles.allowedSize(Int64(data.count)) else { throw SubtitleIOError.tooLarge }
        try Task.checkCancellation()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tbox-subtitle-" + UUID().uuidString)
            .appendingPathExtension(SubtitleFiles.fileExtension(fileName))
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Read a security-scoped Files-provider URL before releasing its access.
    static func readLocal(_ url: URL) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard SubtitleFiles.supported(url.lastPathComponent) else { throw SubtitleIOError.unsupported }
            var coordinationError: NSError?
            var result: Result<Data, Error>?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
                result = Result {
                    let values = try readable.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
                    guard values.isRegularFile == true, values.isSymbolicLink != true,
                          let size = values.fileSize, SubtitleFiles.allowedSize(Int64(size)) else { throw SubtitleIOError.tooLarge }
                    let handle = try FileHandle(forReadingFrom: readable)
                    defer { try? handle.close() }
                    let data = try handle.read(upToCount: SubtitleFiles.maximumBytes + 1) ?? Data()
                    guard SubtitleFiles.allowedSize(Int64(data.count)) else { throw SubtitleIOError.tooLarge }
                    return data
                }
            }
            if let coordinationError { throw coordinationError }
            guard let result else { throw SubtitleIOError.invalidData }
            return try result.get()
        }.value
    }

    private final class HTTPSRedirects: NSObject, URLSessionTaskDelegate {
        let allowedHost: String?
        init(allowedHost: String?) { self.allowedHost = allowedHost }
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            guard let url = request.url, url.scheme?.lowercased() == "https",
                  url.user == nil, url.password == nil,
                  // Authenticated API requests must not redirect at all.
                  allowedHost == nil else { completionHandler(nil); return }
            completionHandler(request)
        }
    }

    static func fetch(_ request: URLRequest, maximumBytes: Int = SubtitleFiles.maximumBytes,
                      authenticatedHost: String? = nil) async throws -> Data {
        guard let url = request.url, url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              authenticatedHost == nil || url.host?.lowercased() == authenticatedHost else { throw SubtitleIOError.badURL }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 60
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration, delegate: HTTPSRedirects(allowedHost: authenticatedHost), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw SubtitleIOError.invalidData }
        guard (200..<300).contains(http.statusCode) else { throw SubtitleIOError.badResponse(http.statusCode) }
        guard response.expectedContentLength <= Int64(maximumBytes) else { throw SubtitleIOError.tooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maximumBytes else { throw SubtitleIOError.tooLarge }
            data.append(byte)
        }
        try Task.checkCancellation()
        guard !data.isEmpty else { throw SubtitleIOError.invalidData }
        return data
    }
}

func subtitleL(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: key, table: "SubtitleFeatures")
}

extension CloudSubtitleSource {
    /// All text sidecars in the same download; exact name/language matches first.
    @MainActor static func candidates(files: [TorrentFile], video: TorrentFile,
                                      resolve: @escaping @MainActor (Int) async throws -> URL) -> [CloudSubtitleSource] {
        guard video.isVideo else { return [] }
        return files.filter { $0.id != video.id && SubtitleFiles.supported($0.displayName) &&
            ($0.size == 0 || SubtitleFiles.allowedSize($0.size)) }
            .sorted { lhs, rhs in
                let a = SubtitleFiles.matches(lhs.displayName, video: video.displayName)
                let b = SubtitleFiles.matches(rhs.displayName, video: video.displayName)
                if a != b { return a }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            .map { file in
                CloudSubtitleSource(id: file.id, name: file.name,
                                    language: SubtitleFiles.languageHint(file.displayName, video: video.displayName),
                                    resolve: { try await resolve(file.id) })
            }
    }
}
