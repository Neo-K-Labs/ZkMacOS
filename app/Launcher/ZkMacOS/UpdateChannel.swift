import CryptoKit
import Foundation

nonisolated enum UpdateChannel: String {
    case stable, preRelease

    private static let releases = "https://github.com/Neo-K-Labs/ZkMacOS/releases"
    static let stableFeed = URL(string: "\(releases)/latest/download/appcast.xml")!
    static let releaseList = URL(string: "https://api.github.com/repos/Neo-K-Labs/ZkMacOS/releases?per_page=30")!

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name, state: String
        }
        let tag_name: String
        let draft, prerelease: Bool
        let published_at: String?
        let assets: [Asset]

        var eligible: Bool {
            guard prerelease, !draft, published_at != nil,
                  let match = tag_name.wholeMatch(of: #/([0-9]{4})([0-9]{2})\.([0-9]{2})\.[0-9]{1,9}/#),
                  let year = Int(match.1), let month = Int(match.2), let day = Int(match.3),
                  DateComponents(year: year, month: month, day: day).isValidDate(in: Calendar(identifier: .gregorian))
            else { return false }
            let uploaded = Set(assets.filter { $0.state == "uploaded" }.map(\.name))
            return uploaded.isSuperset(of: ["appcast.xml", "Zero-K-macOS-arm64.dmg"])
        }
    }

    static func discover() async -> URL {
        guard let encoded = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              let key = Data(base64Encoded: encoded),
              let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let installed = Int(version) else { return stableFeed }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 4
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        return await preRelease.selectFeed(publicKey: key, installed: installed) { url in
            let (data, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  response.url?.scheme == "https", data.count <= 2_000_000 else {
                throw URLError(.badServerResponse)
            }
            return data
        }
    }

    // Bound discovery to one GitHub page and four recent candidate feeds. Publication
    // time limits the search only. Signed build numbers decide ordering, never CalVer.
    func selectFeed(publicKey: Data, installed: Int,
                    fetch: @escaping @Sendable (URL) async throws -> Data) async -> URL {
        guard self == .preRelease,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey),
              let body = try? await fetch(Self.releaseList),
              let list = try? JSONDecoder().decode([Release].self, from: body) else { return Self.stableFeed }
        let candidates = list.filter(\.eligible).sorted { ($0.published_at ?? "") > ($1.published_at ?? "") }.prefix(4)
        guard !candidates.isEmpty, !Task.isCancelled else { return Self.stableFeed }

        return await withTaskGroup(of: (URL, Int)?.self) { group in
            func addFeed(_ url: URL, tag: String?) {
                group.addTask {
                    guard let data = try? await fetch(url),
                          let build = Self.signedBuild(data, key: key, tag: tag) else { return nil }
                    return (url, build)
                }
            }
            addFeed(Self.stableFeed, tag: nil)
            for release in candidates {
                let tag = release.tag_name
                addFeed(URL(string: "\(Self.releases)/download/\(tag)/appcast.xml")!, tag: tag)
            }

            var stable: Int?
            var newest: (url: URL, build: Int)?
            for await case let (url, build)? in group {
                if url == Self.stableFeed {
                    stable = build
                } else if build > (newest?.build ?? installed) {
                    newest = (url, build)
                }
            }
            guard let stable, let newest, newest.build > stable else { return Self.stableFeed }
            return newest.url
        }
    }

    // Fetch the exact tag anonymously so a draft or local packaging run cannot
    // activate reporting. Verify cached proof against the running binary on every launch.
    static func publishedRelease(latest: Bool = false) async -> Bool {
        let bundle = Bundle.main
        guard let url = bundle.executableURL,
              let tag = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              tag.wholeMatch(of: #/[0-9]{6}\.[0-9]{2}\.[0-9]+/#) != nil,
              let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let number = Int(build), number > 0,
              let encoded = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              let raw = Data(base64Encoded: encoded),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let cache = "MacOSPublishedAppcast"
        if !latest, let proof = UserDefaults.standard.data(forKey: cache),
           signedBuild(proof, key: key, tag: tag, launcher: digest) == number { return true }
        let config = URLSessionConfiguration.ephemeral
        config.allowsConstrainedNetworkAccess = false
        config.timeoutIntervalForResource = 5
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let feed = latest ? stableFeed : URL(string: "\(releases)/download/\(tag)/appcast.xml")!
        var request = URLRequest(url: feed)
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        guard let (proof, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https",
              !latest || (Int(http.value(forHTTPHeaderField: "Age") ?? "0") ?? 0) < 60,
              signedBuild(proof, key: key, tag: tag, launcher: digest) == number else { return false }
        UserDefaults.standard.set(proof, forKey: cache)
        return true
    }

    // Preflight only the single-item format produced by scripts/generate-appcast.py
    // and Sparkle 2.10 sign_update. Sparkle independently fetches and verifies the
    // selected feed and archive. Never merge or rewrite either signed document.
    static func signedBuild(_ data: Data, key: Curve25519.Signing.PublicKey, tag: String?, launcher: String? = nil) -> Int? {
        guard data.count <= 256_000,
              let marker = data.range(of: Data("<!-- sparkle-signatures:\n".utf8), options: .backwards),
              let trailer = String(data: data[marker.upperBound...], encoding: .utf8),
              let fields = trailer.wholeMatch(of: #/edSignature: ([A-Za-z0-9+/=]+)\nlength: ([0-9]+)\n-->\n?/#),
              Int(fields.2) == marker.lowerBound,
              let signature = Data(base64Encoded: String(fields.1)) else { return nil }
        let xml = data.prefix(marker.lowerBound)
        guard key.isValidSignature(signature, for: xml),
              let document = try? XMLDocument(data: xml, options: .nodeLoadExternalEntitiesNever),
              let items = try? document.nodes(forXPath: "/rss/channel/item"), items.count == 1,
              let item = items.first as? XMLElement else { return nil }
        let namespace = "http://www.andymatuschak.org/xml-namespaces/sparkle"
        func value(_ name: String) -> String? {
            item.elements(forLocalName: name, uri: namespace).first?.stringValue
        }
        guard let version = value("version"), let build = Int(version), build > 0,
              String(build) == version else { return nil }
        if let launcher, item.elements(forName: "launcherSHA256").first?.stringValue != launcher { return nil }
        if let tag {
            guard value("shortVersionString") == tag,
                  let enclosure = item.elements(forName: "enclosure").first,
                  let link = enclosure.attribute(forName: "url")?.stringValue,
                  let archive = URL(string: link), archive.scheme == "https", archive.host == "github.com",
                  archive.path.hasSuffix("/ZkMacOS/releases/download/\(tag)/Zero-K-macOS-arm64.dmg"),
                  let encoded = enclosure.attribute(forLocalName: "edSignature", uri: namespace)?.stringValue,
                  Data(base64Encoded: encoded)?.count == 64 else { return nil }
            if let minimum = value("minimumSystemVersion") {
                let os = ProcessInfo.processInfo.operatingSystemVersion
                let current = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
                guard minimum.compare(current, options: .numeric) != .orderedDescending else { return nil }
            }
        }
        return build
    }
}

// Sparkle asks for the feed synchronously, sometimes several times in a check.
// Keep discovery off the main thread and discard results even after a switch
// away and back to the same channel.
@MainActor
final class UpdateFeedSelection {
    private var discovery: Task<Void, Never>?
    private var candidate: (url: URL, expires: ContinuousClock.Instant)?

    var url: URL {
        guard let candidate, candidate.expires > .now else { return UpdateChannel.stableFeed }
        return candidate.url
    }

    func reset() {
        discovery?.cancel()
        discovery = nil
        candidate = nil
    }

    func prepare(_ channel: UpdateChannel,
                 discover: @escaping @Sendable () async -> URL = { await UpdateChannel.discover() },
                 completion: @escaping @MainActor () -> Void) {
        reset()
        guard channel == .preRelease else {
            completion()
            return
        }
        discovery = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let url = await discover()
            guard !Task.isCancelled, let self else { return }
            self.candidate = (url, .now + .seconds(300))
            self.discovery = nil
            completion()
        }
    }
}
