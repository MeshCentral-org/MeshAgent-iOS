import Foundation

// Passes console commands from the extension to the app, and the answers back. Each command and
// answer is a small file in a shared folder, which the extension creates and removes.
struct BroadcastConsoleBridge {
    struct Command: Codable {
        let text: String
        let expiresAt: TimeInterval
    }

    let directory: URL

    init?(requestID: String) {
        guard UUID(uuidString: requestID) != nil,
            let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: "group.com.thedevryan.meshagent.ios")
        else { return nil }
        directory = container.appendingPathComponent("BroadcastConsole-\(requestID)", isDirectory: true)
    }

    // MARK: - Shared Folder
    func prepare() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Commands
    func submit(_ command: Command, id: UUID) throws {
        try JSONEncoder().encode(command).write(to: commandURL(id), options: .atomic)
    }

    func takeCommands() -> [(UUID, Command)] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { file -> (UUID, Command)? in
            guard file.pathExtension == "command",
                let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                let data = try? Data(contentsOf: file),
                let command = try? JSONDecoder().decode(Command.self, from: data),
                (try? FileManager.default.removeItem(at: file)) != nil
            else { return nil }
            return (id, command)
        }.sorted { $0.1.expiresAt < $1.1.expiresAt }
    }

    // MARK: - Answers
    func reply(_ text: String, to id: UUID) {
        try? Data(text.utf8).write(to: replyURL(id), options: .atomic)
    }

    func takeReply(for id: UUID) -> String? {
        let url = replyURL(id)
        guard let data = try? Data(contentsOf: url) else { return nil }
        try? FileManager.default.removeItem(at: url)
        return String(decoding: data, as: UTF8.self)
    }

    func discard(_ id: UUID) {
        try? FileManager.default.removeItem(at: commandURL(id))
        try? FileManager.default.removeItem(at: replyURL(id))
    }

    // MARK: - File Names
    private func commandURL(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("command")
    }

    private func replyURL(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("reply")
    }
}

// MARK: - Console Command Rules
// Used by the app and the extension.
enum ConsoleCommand {
    static let helpText = """
        Available commands: alert, battery, dial, flash, netinfo, openbrowser, openurl,
          serverlog, sysinfo, storageinfo, toast, uiclose, uistate, vibrate
        """

    // Only allow web links and normal phone numbers. Returns nil for anything else.
    static func allowedURL(_ value: String, command: String) -> URL? {
        switch command {
        case "openbrowser", "openurl":
            guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
                scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty,
                url.user == nil, url.password == nil
            else { return nil }
            return url
        case "dial":
            let number = value.filter { !" -().".contains($0) }
            let digits = number.hasPrefix("+") ? number.dropFirst() : number[...]
            guard (1...15).contains(digits.count), digits.utf8.allSatisfy({ (48...57).contains($0) })
            else { return nil }
            return URL(string: "tel:\(number)")
        default:
            return nil
        }
    }

    // The notification for a link the server sent. Chats open MeshCentral's messenger page.
    static func linkRequest(for url: URL, sender: String?) -> (title: String, body: String) {
        let name = sender.flatMap { $0.isEmpty ? nil : $0 } ?? "Your support operator"
        if url.lastPathComponent == "messenger" {
            return ("Chat request", "\(name) wants to chat with you. Tap to open the chat.")
        }
        return ("Open a page", "\(name) wants to open a page on \(url.host ?? ""). Tap to open it.")
    }

    // Splits a command into words. Text in quotes stays together.
    static func arguments(_ text: String) -> [String] {
        var arguments: [String] = []
        var current = ""
        var quoted = false
        for character in text {
            if character == "\"" {
                quoted.toggle()
            } else if character == " " && !quoted {
                if !current.isEmpty {
                    arguments.append(current)
                    current = ""
                }
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { arguments.append(current) }
        return arguments
    }
}
