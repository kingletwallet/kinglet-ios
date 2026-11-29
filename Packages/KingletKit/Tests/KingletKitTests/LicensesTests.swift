import Foundation
import Testing
@testable import KingletKit

/// The Licenses screen's data (db-24): the file scripts/licenses.py writes, and the text as
/// the phone shows it.
struct LicensesTests {
    // MARK: The file

    static let sample = Data("""
    {"components": [
      {"name": "Kinglet", "license": "MIT OR Apache-2.0", "texts": ["a", "b"]},
      {"name": "uniffi", "version": "0.31.2", "license": "MPL-2.0",
       "source": "https://crates.io/crates/uniffi/0.31.2", "texts": ["c"]}
     ],
     "texts": {"a": "MIT text", "b": "Apache text", "c": "MPL text"}}
    """.utf8)

    @Test func aComponentHasItsTextsInOrder() throws {
        let licenses = try Licenses(json: Self.sample)
        #expect(licenses.components.map(\.name) == ["Kinglet", "uniffi"])
        #expect(licenses.texts(of: licenses.components[0]) == ["MIT text", "Apache text"])
        #expect(licenses.components[0].version == nil)
        #expect(licenses.components[1].source == URL(string: "https://crates.io/crates/uniffi/0.31.2"))
    }

    @Test func aTextThatIsMissingFailsTheFile() {
        let broken = Data("""
        {"components": [{"name": "ring", "version": "0.17.14", "license": "ISC", "texts": ["x"]}],
         "texts": {}}
        """.utf8)
        #expect(throws: Licenses.MissingText(component: "ring")) { try Licenses(json: broken) }
    }

    /// The file in the app, as generated from this build. Read from the repository, since
    /// the app's resources are not in the package.
    @Test func theAppsFileIsWhole() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "App/Resources/Licenses.json")
        let licenses = try Licenses(json: Data(contentsOf: url))
        #expect(licenses.components.first?.name == "Kinglet")
        let names = Set(licenses.components.map(\.name))
        for name in ["bdk_wallet", "BlakeUR", "electrum-client", "ring", "uniffi", "SQLite", "Poppins"] {
            #expect(names.contains(name), "\(name) missing")
        }
        #expect(!names.contains("aws-lc-rs"))
        for component in licenses.components {
            #expect(!licenses.texts(of: component).isEmpty, "\(component.name) has no text")
            if component.license.contains("MPL-2.0") {
                #expect(component.source != nil, "\(component.name) needs a source link")
                #expect(licenses.texts(of: component).contains { $0.contains("Mozilla Public License Version 2.0") })
            }
        }
    }

    // MARK: By license

    static func licenses(_ components: [(String, String)]) throws -> Licenses {
        let entries = ([("Kinglet", "MIT OR Apache-2.0")] + components).map { name, license in
            #"{"name": "\#(name)", "version": "1.0", "license": "\#(license)", "texts": ["t"]}"#
        }
        return try Licenses(json: Data(#"{"components": [\#(entries.joined(separator: ","))], "texts": {"t": "x"}}"#.utf8))
    }

    @Test func spellingsOfOneLicenseAreOneGroup() {
        #expect(Licenses.normalized("MIT/Apache-2.0") == "Apache-2.0 OR MIT")
        #expect(Licenses.normalized("MIT OR Apache-2.0") == "Apache-2.0 OR MIT")
        #expect(Licenses.normalized("Zlib OR Apache-2.0 OR MIT") == "Apache-2.0 OR MIT OR Zlib")
        #expect(Licenses.normalized("Apache-2.0 AND ISC") == "Apache-2.0 AND ISC")
        #expect(Licenses.normalized("ISC AND Apache-2.0") == "ISC AND Apache-2.0")
        #expect(Licenses.normalized("Apache-2.0 WITH LLVM-exception OR MIT") == "Apache-2.0 WITH LLVM-exception OR MIT")
        #expect(Licenses.normalized("(MIT OR Apache-2.0) AND Unicode-3.0") == "(MIT OR Apache-2.0) AND Unicode-3.0")
        // Split at OR, this one would come apart inside its parentheses.
        #expect(Licenses.normalized("Unicode-3.0 AND (MIT OR Apache-2.0)") == "Unicode-3.0 AND (MIT OR Apache-2.0)")
    }

    @Test func groupsAreMostUsedFirstWithoutKinglet() throws {
        let licenses = try Self.licenses([
            ("anyhow", "MIT OR Apache-2.0"), ("bitcoin", "CC0-1.0"), ("fs-err", "MIT/Apache-2.0"),
            ("ring", "Apache-2.0 AND ISC"), ("subtle", "BSD-3-Clause"), ("zeroize", "Apache-2.0 OR MIT"),
        ])
        #expect(licenses.groups.map(\.license) == ["Apache-2.0 OR MIT", "Apache-2.0 AND ISC", "BSD-3-Clause", "CC0-1.0"])
        #expect(licenses.groups[0].components.map(\.name) == ["anyhow", "fs-err", "zeroize"])
        #expect(!licenses.groups.flatMap(\.components).contains { $0.name == "Kinglet" })
    }

    // MARK: The text on the phone

    @Test func wrappedLinesOfAParagraphAreJoined() {
        let text = """
        Permission is hereby granted, free of charge, to any person obtaining a copy of
        this software and associated documentation files (the "Software"), to deal in
        the Software without restriction.

        THE SOFTWARE IS PROVIDED "AS IS".
        """
        #expect(LicenseText.reflowed(text) == """
        Permission is hereby granted, free of charge, to any person obtaining a copy of \
        this software and associated documentation files (the "Software"), to deal in \
        the Software without restriction.

        THE SOFTWARE IS PROVIDED "AS IS".
        """)
    }

    @Test func headingsAndTheLineAfterAShortLineStay() {
        let text = """
                                         Apache License
                                   Version 2.0, January 2004
                                http://www.apache.org/licenses/
        Short line.
        Next line.
        """
        #expect(LicenseText.reflowed(text) == """
        Apache License
        Version 2.0, January 2004
        http://www.apache.org/licenses/
        Short line.
        Next line.
        """)
    }

    @Test func listItemsStartTheirOwnLine() {
        let text = """
              You must give any other recipients of the Work or Derivative Works a
              copy of this License, under these conditions, and the following ones:
              (a) You must give any other recipients of the Work or Derivative Works
                  a copy of this License; and
              (b) You must cause any modified files to carry prominent notices
              1. Definitions.
              - a dash item that is here
        """
        #expect(LicenseText.reflowed(text) == """
        You must give any other recipients of the Work or Derivative Works a \
        copy of this License, under these conditions, and the following ones:
        (a) You must give any other recipients of the Work or Derivative Works \
        a copy of this License; and
        (b) You must cause any modified files to carry prominent notices
        1. Definitions.
        - a dash item that is here
        """)
    }

    @Test func aTextWithoutWrappingIsUnchanged() {
        let text = "One long line that the author never wrapped, which is how SPDX ships some texts.\n\nSecond."
        #expect(LicenseText.reflowed(text) == text)
    }
}
