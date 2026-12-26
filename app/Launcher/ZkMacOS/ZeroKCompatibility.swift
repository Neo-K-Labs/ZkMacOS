import Foundation
import Network
import zlib
@preconcurrency import Sentry

nonisolated enum ZeroKCompatibility {
    static var environmentOverride: Bool? {
        switch ProcessInfo.processInfo.environment["COMPAT_CHECK"]?.lowercased() {
        case "true": return true
        case "false": return false
        default: return nil
        }
    }

    static var checksEnabled: Bool { checksEnabled(skippingNextLaunch: false) }

    static func checksEnabled(skippingNextLaunch: Bool) -> Bool {
        if let environmentOverride { return environmentOverride }
        #if ZKMACOS_RELEASE
        return !skippingNextLaunch
        #else
        return false
        #endif
    }

    struct Baseline: Decodable {
        struct Recoil: Decodable {
            let engineVersion: String
        }

        struct Chobby: Decodable {
            let upstreamBase: String
            let supportedGameVersion: String
        }

        let recoil: Recoil
        let chobby: Chobby

        static func load(from resources: URL) throws -> Self {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let data = try Data(contentsOf: resources.appendingPathComponent("sources.lock.json"))
            return try decoder.decode(Self.self, from: data)
        }

        func confirmedBlocks(_ latest: Requirements) -> [String: String] {
            var blocks: [String: String] = [:]
            if latest.engine.count <= 80,
               latest.engine.wholeMatch(of: #/[0-9]+(?:\.[0-9]+)+(?:-[0-9]+-g[a-fA-F0-9]+)?/#) != nil,
               isAtLeast(recoil.engineVersion, latest.engine) == false {
                blocks["engine"] = latest.engine
            }
            if latest.chobbyIsCurrent == false, let version = latest.chobbyVersion,
               version.count <= 80, version.wholeMatch(of: #/Chobby v[0-9]+(?:\.[0-9]+)+/#) != nil {
                blocks["chobby"] = version
            }
            return blocks
        }

        func mismatches(with latest: Requirements) -> [String] {
            var components: [String] = []
            if isAtLeast(recoil.engineVersion, latest.engine) != true {
                components.append("engine")
            }
            // Chobby fetches the exact game archive on demand; only bundled components can block Play.
            if latest.chobbyIsCurrent == false {
                components.append("Chobby")
            }
            return components
        }
    }

    struct Requirements: Sendable {
        let engine: String
        let lobbyGame: String
        let chobbyIsCurrent: Bool?
        var chobbyVersion: String? = nil
    }

    struct Welcome: Decodable {
        let engine: String
        let game: String

        enum CodingKeys: String, CodingKey {
            case engine = "Engine"
            case game = "Game"
        }
    }

    struct RapidRelease {
        let name: String
        let revisions: Set<String>
        let checkedRevisionName: String?
    }

    enum CheckError: Error {
        case invalidResponse
        case timedOut
    }

    static func fetchRequirements(chobbyRevision: String, span: (any Sentry.Span)? = nil) async throws -> Requirements {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 8
        let session = URLSession(configuration: configuration)
        // Bound the full HTTP check, including the GitHub request after Rapid.
        let deadline = ContinuousClock.now.advanced(by: .seconds(9))
        let stopRequests = Task {
            try await ContinuousClock().sleep(until: deadline, tolerance: .zero)
            session.invalidateAndCancel()
        }
        defer {
            stopRequests.cancel()
            session.invalidateAndCancel()
        }

        async let lobby = timed(span, "lobby.welcome") { try await WelcomeConnection.read() }
        async let chobby = try? checkChobby(chobbyRevision, session: session, span: span)
        let welcome = try await lobby
        let checked = await chobby
        return Requirements(engine: welcome.engine, lobbyGame: welcome.game, chobbyIsCurrent: checked?.0,
                            chobbyVersion: checked?.1)
    }

    private static func timed<T>(_ parent: (any Sentry.Span)?, _ name: String,
                                 _ operation: () async throws -> T) async rethrows -> T {
        let child = parent?.startChild(operation: name)
        do {
            let result = try await operation()
            child?.finish(status: .ok)
            return result
        } catch {
            let timeout = error as? CheckError == .timedOut || (error as? URLError)?.code == .timedOut
            child?.finish(status: Task.isCancelled ? .cancelled : timeout ? .deadlineExceeded : .unavailable)
            throw error
        }
    }

    private static func checkChobby(_ revision: String, session: URLSession, span: (any Sentry.Span)?) async throws -> (Bool, String) {
        let stable = try await timed(span, "rapid.zkmenu") {
            try await fetchRapidRelease("zkmenu", checking: revision, session: session)
        }
        guard !stable.revisions.isEmpty else { throw CheckError.invalidResponse }
        return (try await chobbyIsCurrent(revision, stable: stable, session: session, span: span), stable.name)
    }

    private static func isAtLeast(_ local: String, _ minimum: String, prefix: String = "") -> Bool? {
        if local == minimum && local.hasPrefix(prefix) { return true }
        func parse(_ version: String) -> (parts: [Int], distance: Int, hash: String?)? {
            guard version.hasPrefix(prefix),
                  let match = version.dropFirst(prefix.count).wholeMatch(
                    of: #/([0-9]+(?:\.[0-9]+)*)(?:-([0-9]+)-g([a-fA-F0-9]+)(?: \S+)?)?/#)
            else { return nil }
            let fields = match.1.split(separator: ".")
            var parts = fields.compactMap { Int($0) }
            guard parts.count == fields.count, let distance = Int(match.2 ?? "0") else { return nil }
            while parts.last == 0 { parts.removeLast() }
            return (parts, distance, match.3?.lowercased())
        }

        guard let local = parse(local), let minimum = parse(minimum) else { return nil }
        for (have, need) in zip(local.parts, minimum.parts) where have != need { return have > need }
        if local.parts.count != minimum.parts.count { return local.parts.count > minimum.parts.count }
        if local.distance != minimum.distance { return local.distance > minimum.distance }
        return local.hash == minimum.hash
    }

    static func chobbyIsCurrent(_ revision: String, stable: RapidRelease, session: URLSession, span: (any Sentry.Span)? = nil) async throws -> Bool {
        if stable.revisions.contains(revision) { return true }
        if let local = stable.checkedRevisionName, let isCurrent = isAtLeast(local, stable.name, prefix: "Chobby v") {
            return isCurrent
        }
        guard revision.wholeMatch(of: #/[a-fA-F0-9]{40}/#) != nil else { throw CheckError.invalidResponse }

        // Rapid identifies the live package by commit. A build on top of that commit is current.
        var comparedAll = true
        for base in stable.revisions.sorted() {
            guard base.wholeMatch(of: #/[a-fA-F0-9]{40}/#) != nil else { throw CheckError.invalidResponse }
            let url = URL(string: "https://api.github.com/repos/ZeroK-RTS/Chobby/compare/\(base)...\(revision)?per_page=1")!
            var request = URLRequest(url: url)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await timed(span, "github.compare") { try await session.data(for: request) }
            guard let status = (response as? HTTPURLResponse)?.statusCode else { throw CheckError.invalidResponse }
            if status == 404 {
                comparedAll = false
                continue
            }
            guard status == 200 else { throw CheckError.invalidResponse }
            if try chobbyComparisonIsCurrent(data) { return true }
        }
        guard comparedAll else { throw CheckError.invalidResponse }
        return false
    }

    static func chobbyComparisonIsCurrent(_ data: Data) throws -> Bool {
        struct Comparison: Decodable {
            enum Status: String, Decodable { case ahead, identical, behind, diverged }
            let status: Status
        }
        let status = try JSONDecoder().decode(Comparison.self, from: data).status
        return status == .ahead || status == .identical
    }

    static func parseWelcome(_ line: Data) throws -> Welcome {
        let prefix = Data("Welcome ".utf8)
        guard line.starts(with: prefix) else { throw CheckError.invalidResponse }
        let welcome = try JSONDecoder().decode(Welcome.self, from: line.dropFirst(prefix.count))
        guard !welcome.engine.trimmingCharacters(in: .whitespaces).isEmpty, welcome.game.hasPrefix("Zero-K ") else {
            throw CheckError.invalidResponse
        }
        return welcome
    }

    private static func fetchRapidRelease(_ repository: String, checking revision: String? = nil, session: URLSession) async throws -> RapidRelease {
        let url = URL(string: "https://repos.springrts.com/\(repository)/versions.gz")!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 1_048_576 else {
            throw CheckError.invalidResponse
        }
        return try parseRapidRelease(data, repository: repository, checking: revision)
    }

    static func parseRapidRelease(_ data: Data, repository: String, checking revision: String? = nil) throws -> RapidRelease {
        let plain = data.starts(with: [0x1f, 0x8b]) ? try gunzip(data) : data
        guard let text = String(data: plain, encoding: .utf8) else { throw CheckError.invalidResponse }

        let rows = text.split(whereSeparator: \.isNewline)
        let tag = "\(repository):stable"
        guard let stable = rows.lazy
            .map({ $0.split(separator: ",", maxSplits: 3, omittingEmptySubsequences: false) })
            .first(where: { $0.count == 4 && $0[0] == tag }),
            !stable[1].isEmpty, !stable[3].isEmpty else { throw CheckError.invalidResponse }

        let revisionPrefix = "\(repository):git:"
        var revisions = Set<String>()
        var checkedRevisionName: String?
        for row in rows where row.hasPrefix(revisionPrefix) {
            let fields = row.split(separator: ",", maxSplits: 3, omittingEmptySubsequences: false)
            guard fields.count == 4 else { continue }
            let commit = fields[0].dropFirst(revisionPrefix.count)
            if fields[1] == stable[1] { revisions.insert(String(commit)) }
            if let revision, commit == revision { checkedRevisionName = String(fields[3]) }
        }
        return RapidRelease(name: String(stable[3]), revisions: revisions, checkedRevisionName: checkedRevisionName)
    }

    static func gunzip(_ data: Data) throws -> Data {
        try data.withUnsafeBytes { input -> Data in
            var stream = z_stream()
            stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)
            guard inflateInit2_(&stream, 31, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                throw CheckError.invalidResponse
            }
            defer { inflateEnd(&stream) }

            var output = Data()
            var chunk = [UInt8](repeating: 0, count: 32_768)
            let capacity = chunk.count
            while output.count <= 4_194_304 {
                let status = chunk.withUnsafeMutableBufferPointer { bytes in
                    stream.next_out = bytes.baseAddress
                    stream.avail_out = uInt(capacity)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                output.append(contentsOf: chunk.prefix(capacity - Int(stream.avail_out)))
                if status == Z_STREAM_END { return output }
                guard status == Z_OK else { break }
            }
            throw CheckError.invalidResponse
        }
    }

    private final class WelcomeConnection: @unchecked Sendable {
        // The connection and its timeout deliver on this same serial queue.
        private let queue = DispatchQueue(label: "org.zerok.macos.compatibility")
        private let connection = NWConnection(host: "zero-k.info", port: 8200, using: .tcp)
        private var continuation: CheckedContinuation<Welcome, Error>?
        private var buffer = Data()

        static func read() async throws -> Welcome {
            try await withCheckedThrowingContinuation { continuation in
                let reader = WelcomeConnection()
                reader.continuation = continuation
                reader.start()
            }
        }

        private func start() {
            connection.stateUpdateHandler = { [self] state in
                switch state {
                case .ready: receive()
                case .failed(let error): finish(.failure(error))
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + .seconds(6)) { [weak self] in
                self?.finish(.failure(CheckError.timedOut))
            }
        }

        private func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { [self] data, _, complete, error in
                if let error {
                    finish(.failure(error))
                    return
                }
                if let data { buffer.append(data) }
                if buffer.count > 65_536 {
                    finish(.failure(CheckError.invalidResponse))
                } else if let newline = buffer.firstIndex(of: 10) {
                    finish(Result { try parseWelcome(buffer.prefix(upTo: newline)) })
                } else if complete {
                    finish(.failure(CheckError.invalidResponse))
                } else {
                    receive()
                }
            }
        }

        private func finish(_ result: Result<Welcome, Error>) {
            guard let continuation else { return }
            self.continuation = nil
            connection.stateUpdateHandler = nil
            connection.cancel()
            continuation.resume(with: result)
        }
    }
}
