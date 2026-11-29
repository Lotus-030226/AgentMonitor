import Foundation

/// Sends the words of an answer to the Claude desktop app's next-step box into its session through the
/// `agent-monitor-reply` mod, which runs in each Claude Code session.
///
/// The folder holds one set of files for each session:
/// - `<session>.ready`: the mod writes it when the session starts, and `ended` in it when the session ends.
/// - `<session>.json`: the app writes `{"id", "text", "at"}`; the mod sends `text` as the user's next message,
///   only when `at` (milliseconds since 1970) is after its question opened.
/// - `<session>.ack`: the mod writes the `id` it sent.
///
/// The mod takes a reply only while its session waits on a next-step question, and never text that starts with `!`
/// or `/`, so a file another local program writes cannot run a command or speak for the user at any other time.
public struct ClaudeDesktopReplyChannel: Sendable {
    public enum Failure: Error, Equatable {
        /// The session id is not a plain Claude session id, so it cannot name a file.
        case invalidSession
        /// The session started without the mod, or the folder is not a plain folder.
        case noMod
        /// The words would run a command or a slash command in the session.
        case refused
        /// The mod did not take the words in time.
        case notTaken
    }

    public let folder: URL
    public var timeout: Duration
    public var poll: Duration
    /// How long to look for a late ack after the request is withdrawn: one mod tick and some.
    public var grace: Duration

    public init(folder: URL = AppSupport.directory.appendingPathComponent("claude-replies", isDirectory: true),
                timeout: Duration = .seconds(5), poll: Duration = .milliseconds(200), grace: Duration = .milliseconds(1500)) {
        self.folder = folder
        self.timeout = timeout
        self.poll = poll
        self.grace = grace
    }

    /// Makes the shared folder, readable by this user only, so the mod can mark a session ready.
    public func prepare() {
        let manager = FileManager.default
        guard !isLink(folder) else { return }
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        removeLeftovers(olderThan: Date().addingTimeInterval(-7 * 86400))
    }

    /// Removes the files of sessions that have not changed since `date`.
    func removeLeftovers(olderThan date: Date) {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where ["ready", "ack", "json"].contains((name as NSString).pathExtension) {
            let file = folder.appendingPathComponent(name)
            guard let changed = (try? manager.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date,
                  changed < date else { continue }
            try? manager.removeItem(at: file)
        }
    }

    /// Whether the session started with the mod and has not ended.
    public func isReady(_ sessionID: String) -> Bool {
        guard Self.isSessionID(sessionID), !isLink(folder) else { return false }
        let ready = url(sessionID, "ready")
        guard !isLink(ready), let text = try? String(contentsOf: ready, encoding: .utf8) else { return false }
        return text.trimmingCharacters(in: .whitespacesAndNewlines) != "ended"
    }

    /// The host's reply for `ClaudeDesktopAsks.show`.
    public var reply: ClaudeDesktopAsks.Reply {
        let channel = self
        return { sessionID, words in try await channel.send(words, to: sessionID) }
    }

    /// Writes `words` for `sessionID` and waits until the mod says it sent them. No request file stays after it returns
    /// or throws, a cancelled wait included.
    public func send(_ words: String, to sessionID: String, id: String = UUID().uuidString) async throws {
        guard Self.isSessionID(sessionID) else { throw Failure.invalidSession }
        guard !Self.runsCommand(words) else { throw Failure.refused }
        guard isReady(sessionID) else { throw Failure.noMod }
        let manager = FileManager.default
        let request = url(sessionID, "json"), ack = url(sessionID, "ack")
        guard !isLink(request) else { throw Failure.noMod }
        let at = Int64(Date().timeIntervalSince1970 * 1000)
        let body = try JSONSerialization.data(withJSONObject: ["id": id, "text": words, "at": at], options: [.sortedKeys])
        try body.write(to: request, options: .atomic)
        defer { try? manager.removeItem(at: request) }
        try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: request.path)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if taken(id, ack) { return }
            try await Task.sleep(for: poll)
        }
        // The mod may have read the request just before the deadline: withdraw it, then look once more.
        try? manager.removeItem(at: request)
        let late = clock.now.advanced(by: grace)
        while clock.now < late {
            try await Task.sleep(for: poll)
            if taken(id, ack) { return }
        }
        throw Failure.notTaken
    }

    private func taken(_ id: String, _ ack: URL) -> Bool {
        guard !isLink(ack), let text = try? String(contentsOf: ack, encoding: .utf8) else { return false }
        return text.trimmingCharacters(in: .whitespacesAndNewlines) == id
    }

    private func url(_ sessionID: String, _ kind: String) -> URL {
        folder.appendingPathComponent(sessionID).appendingPathExtension(kind)
    }

    private func isLink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    /// Claude Code session ids are UUIDs. Only letters, digits and hyphens may name a file here.
    static func isSessionID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-"
        }
    }

    /// Text that starts with `!` runs a shell command and `/` a slash command when typed at the prompt.
    static func runsCommand(_ words: String) -> Bool {
        guard let first = words.trimmingCharacters(in: .whitespacesAndNewlines).first else { return true }
        return first == "!" || first == "/"
    }
}
