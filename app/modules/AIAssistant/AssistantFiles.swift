import Foundation
import AIWorkspace

// File reads for the selected folders. The CLI itself receives no terminal or native file tools.
public final class AssistantFiles: ToolProvider {
    public static let shared = AssistantFiles()
    public static let names: Set<String> = ["assistant_list_files", "assistant_read_file"]
    public var active: Bool { true }
    public func tools() -> [[String: Any]] { [] }
    public func tools(context: ToolContext) -> [[String: Any]] {
        guard !context.roots.isEmpty else { return [] }
        let fields = ["path": AssistantTools.text]
        return [AssistantTools.tool("assistant_list_files", "List a selected directory by absolute path. Use an empty path to see the approved roots.", fields),
                AssistantTools.tool("assistant_read_file", "Read up to 96 KiB of a UTF-8 file in the selected folders by its absolute path.", fields, required: ["path"])]
    }

    public func call(_ name: String, _ arguments: [String: Any], context: ToolContext) -> [String: Any] {
        func reply(_ text: String, failed: Bool = false) -> [String: Any] {
            ["content": [["type": "text", "text": text]], "isError": failed]
        }
        let path = arguments["path"] as? String ?? ""
        if path.isEmpty && name == "assistant_list_files" { return reply(context.roots.map(\.path).joined(separator: "\n")) }
        guard path.hasPrefix("/"), let resolved = Self.resolve(path),
              context.roots.contains(where: { root in
                  guard let base = Self.resolve(root.path) else { return false }
                  return resolved.path == base.path || (root.directory && resolved.path.hasPrefix(base.path + "/"))
              }),
              resolved.pathComponents.allSatisfy({ $0 == "/" || !$0.hasPrefix(".") })
        else { return reply("Path is outside the approved folders or hidden.", failed: true) }
        do {
            if name == "assistant_list_files" {
                let names = try FileManager.default.contentsOfDirectory(atPath: resolved.path)
                return reply(names.filter { !$0.hasPrefix(".") }.sorted().prefix(250).joined(separator: "\n"))
            }
            guard name == "assistant_read_file", try resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            else { return reply("Choose a regular file.", failed: true) }
            let file = try FileHandle(forReadingFrom: resolved)
            defer { try? file.close() }
            let data = try file.read(upToCount: 96 * 1024) ?? Data()
            return reply(String(decoding: data, as: UTF8.self))
        } catch { return reply("Could not read this path.", failed: true) }
    }

    private static func resolve(_ path: String) -> URL? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved))
    }
}
