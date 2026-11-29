import Foundation

/// What the app is built from and the license texts that go with it (db-24), as
/// scripts/licenses.py writes them to Licenses.json from the build itself.
public struct Licenses: Decodable, Sendable {
    public struct Component: Decodable, Hashable, Identifiable, Sendable {
        public let name: String
        /// Nil for Kinglet itself.
        public let version: String?
        /// The SPDX expression, such as "MIT OR Apache-2.0".
        public let license: String
        /// Where the source of exactly this version is. MPL-2.0 asks for it.
        public let source: URL?
        /// Keys into `texts`.
        let texts: [String]

        public var id: String { "\(name) \(version ?? "")" }
    }

    public struct MissingText: Error, Equatable {
        public let component: String
    }

    /// Kinglet first, then the rest by name.
    public let components: [Component]
    let texts: [String: String]

    /// Fails when a component refers to a text the file does not have, so a broken file
    /// shows as an error and not as a license without its text.
    public init(json: Data) throws {
        self = try JSONDecoder().decode(Licenses.self, from: json)
        if let broken = components.first(where: { $0.texts.contains { texts[$0] == nil } }) {
            throw MissingText(component: broken.name)
        }
    }

    public func texts(of component: Component) -> [String] {
        component.texts.compactMap { texts[$0] }
    }

    /// The components of one license, so the screen shows a handful of licenses and not
    /// every crate.
    public struct Group: Hashable, Identifiable, Sendable {
        public let license: String
        /// By name.
        public let components: [Component]

        public var id: String { license }
    }

    /// Everything but Kinglet, by license, the most used first. Spellings of one license
    /// ("MIT/Apache-2.0", "Apache-2.0 OR MIT") are one group.
    public var groups: [Group] {
        Dictionary(grouping: components.dropFirst()) { Self.normalized($0.license) }
            .map { Group(license: $0.key, components: $0.value) }
            .sorted { ($0.components.count, $1.license) > ($1.components.count, $0.license) }
    }

    /// A plain choice of licenses with "/" read as OR, as older crates write it, and the
    /// licenses in alphabetical order. An expression with AND, WITH or parentheses is
    /// left as it is, since its parts do not commute that simply.
    static func normalized(_ expression: String) -> String {
        let choice = expression.replacing("/", with: " OR ")
        guard !["AND", "WITH", "("].contains(where: choice.contains) else { return expression }
        return choice.components(separatedBy: " OR ")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .sorted().joined(separator: " OR ")
    }
}

public enum LicenseText {
    /// Most license files are wrapped at about 80 characters, which breaks into ragged
    /// lines on a phone. This joins a paragraph's lines again. A line stays on its own
    /// after a short line (a heading, a paragraph's last line) and when it starts a list
    /// item. The words are unchanged.
    public static func reflowed(_ text: String) -> String {
        var out: [String] = []
        var previous = ""
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if !out.isEmpty, !line.isEmpty, previous.count >= wrappedWidth, !startsItem(line) {
                out[out.count - 1] += " " + line
            } else {
                out.append(line)
            }
            previous = line
        }
        return out.joined(separator: "\n")
    }

    /// A line at least this long was most likely broken by the wrapping, not by its author.
    static let wrappedWidth = 50

    /// "- ", "* ", "• ", "1. ", "(a) ", "iv) " and the like.
    static func startsItem(_ line: String) -> Bool {
        line.wholeMatch(of: /(?:[-*•]|\(?(?:[0-9]{1,2}|[a-z]|[ivx]{1,4})[.)])\s.*/) != nil
    }
}
