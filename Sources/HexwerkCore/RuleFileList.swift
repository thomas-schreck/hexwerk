import Foundation

/// The YARA rule files and folders of one window. It starts with the saved
/// list. A project file, which may come from someone else, can replace it
/// for its window, but only what the user adds or removes reaches the saved
/// list: `add` and `remove` return it for storing.
public struct RuleFileList: Sendable, Equatable {
    public private(set) var files: [URL]

    /// `saved`: the paths kept across launches.
    public init(saved: [String]) {
        files = saved.map { URL(fileURLWithPath: $0) }
    }

    /// Rules named by a project; none leave the list as it is.
    public mutating func useProject(_ urls: [URL]) {
        if !urls.isEmpty { files = urls }
    }

    /// The new saved list. `saved` is the current one, which another window
    /// may have changed.
    public mutating func add(_ urls: [URL], saved: [String]) -> [String] {
        var saved = saved
        for u in urls {
            if !files.contains(where: { $0.path == u.path }) { files.append(u) }
            if !saved.contains(u.path) { saved.append(u.path) }
        }
        return saved
    }

    /// The new saved list, see `add`.
    public mutating func remove(_ url: URL, saved: [String]) -> [String] {
        files.removeAll { $0.path == url.path }
        return saved.filter { $0 != url.path }
    }
}
