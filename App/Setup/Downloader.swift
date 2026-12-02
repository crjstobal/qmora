import Foundation

/// Logs in to myQNX and downloads files, reporting progress. Uses its own cookie jar so the
/// myQNX session never touches Safari or other apps.
final class Downloader: NSObject, @unchecked Sendable {
    enum Failure: LocalizedError {
        case loginFailed
        case installerNotFound
        case http(Int, String)

        var errorDescription: String? {
            switch self {
            case .loginFailed: "myQNX login failed. Check your email and password."
            case .installerNotFound: "Could not find the QNX Software Center installer for Linux on qnx.com."
            case .http(let code, let url): "HTTP \(code) for \(url)"
            }
        }
    }

    private let session: URLSession

    override init() {
        // An ephemeral configuration has its own in-memory cookie jar. Do not assign
        // `HTTPCookieStorage()`: a plain instance silently stores nothing, so the myQNX session
        // is lost and downloads bounce to an http:// login page that ATS blocks.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .always
        configuration.timeoutIntervalForRequest = 60
        session = URLSession(configuration: configuration)
    }

    // MARK: myQNX

    /// Posts the login form. myQNX answers 200 either way; a successful login shows a Logout link.
    func logIn(user: String, password: String) async throws {
        var request = URLRequest(url: URL(string: "https://www.qnx.com/account/login.html")!)
        request.httpMethod = "POST"
        let boundary = "qmora-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = ""
        for (name, value) in [("userlogin", user), ("password", password)] {
            body += "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n"
        }
        body += "--\(boundary)--\r\n"
        request.httpBody = Data(body.utf8)
        let (data, _) = try await session.data(for: request)
        let page = String(decoding: data, as: UTF8.self)
        guard page.range(of: "logout", options: .caseInsensitive) != nil else { throw Failure.loginFailed }
    }

    /// Finds the latest QNX Software Center installer for Linux hosts on the downloads page.
    func softwareCenterInstallerURL() async throws -> URL {
        let page = URL(string: "https://www.qnx.com/download/group.html?programid=29178")!
        let (data, _) = try await session.data(from: page)
        let html = String(decoding: data, as: UTF8.self)
        let pattern = #/href="(/download/download/\d+/qnx-setup-[^"]+-linux\.run)"/#
        guard let match = html.firstMatch(of: pattern) else { throw Failure.installerNotFound }
        return URL(string: "https://www.qnx.com" + match.1)!
    }

    // MARK: Files

    /// Downloads `url` into `folder`, keeping the server's file name.
    func download(_ url: URL, into folder: URL,
                  progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        try Paths.ensure(folder)
        let destination = folder.appending(path: url.lastPathComponent)
        let delegate = ProgressDelegate(progress: progress)
        let (temporary, response) = try await session.download(from: url, delegate: delegate)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw Failure.http(http.statusCode, url.absoluteString)
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporary, to: destination)
        return destination
    }

    /// Latest signed installer of Apple's `container` tool, from its GitHub releases.
    func containerInstallerURL() async throws -> URL {
        struct Release: Decodable {
            struct Asset: Decodable { let name: String; let browser_download_url: URL }
            let assets: [Asset]
        }
        let api = URL(string: "https://api.github.com/repos/apple/container/releases/latest")!
        let (data, _) = try await session.data(from: api)
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard let asset = release.assets.first(where: { $0.name.hasSuffix("-installer-signed.pkg") }) else {
            throw Failure.http(404, api.absoluteString)
        }
        return asset.browser_download_url
    }
}

private final class ProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let progress: @Sendable (Double) -> Void
    init(progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}
}
