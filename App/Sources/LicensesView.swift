import KingletKit
import SwiftUI

/// What Kinglet is built from and under which licenses (db-24), from Licenses.json, which
/// scripts/licenses.py writes from the build. Kinglet's own license first, then the rest by
/// license, so the screen shows a handful of licenses and not every crate.
struct LicensesView: View {
    @State private var licenses: Result<Licenses, Error>?

    var body: some View {
        Group {
            switch licenses {
            case .success(let licenses):
                List {
                    if let kinglet = licenses.components.first {
                        Section {
                            NavigationLink {
                                LicenseView(component: kinglet, texts: licenses.texts(of: kinglet))
                            } label: {
                                LicenseRow(title: kinglet.name, detail: Text(verbatim: kinglet.license))
                            }
                        }
                    }
                    Section("Built with") {
                        ForEach(licenses.groups) { group in
                            NavigationLink {
                                LicenseGroupView(group: group, licenses: licenses)
                            } label: {
                                LicenseRow(title: group.license,
                                           detail: Text("\(group.components.count) packages"))
                            }
                        }
                    }
                }
            case .failure:
                ContentUnavailableView("Licenses could not be read", systemImage: "doc.questionmark")
            case nil:
                ProgressView()
            }
        }
        .navigationTitle("Licenses")
        .gradientTitle()
        .task {
            licenses = Result {
                guard let url = Bundle.main.url(forResource: "Licenses", withExtension: "json") else {
                    throw CocoaError(.fileNoSuchFile)
                }
                return try Licenses(json: Data(contentsOf: url))
            }
        }
    }
}

private struct LicenseRow: View {
    let title: String
    let detail: Text

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            detail
                .font(.footnote)
                .foregroundStyle(.secondaryText)
        }
    }
}

/// The packages under one license.
struct LicenseGroupView: View {
    let group: Licenses.Group
    let licenses: Licenses

    var body: some View {
        List(group.components) { component in
            NavigationLink {
                LicenseView(component: component, texts: licenses.texts(of: component))
            } label: {
                LabeledContent(component.name, value: component.version ?? "")
            }
        }
        .navigationTitle(group.license)
        .gradientTitle()
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One component's license texts, with a link to the source of exactly this version.
struct LicenseView: View {
    let component: Licenses.Component
    let texts: [String]

    var body: some View {
        List {
            Section {
                LabeledContent("License", value: component.license)
                if let version = component.version {
                    LabeledContent("Version", value: version)
                }
                if let source = component.source {
                    Link("Source code", destination: source)
                }
            }
            ForEach(Array(texts.enumerated()), id: \.offset) { _, text in
                Section {
                    Text(LicenseText.reflowed(text))
                        .font(.footnote)
                        .textSelection(.enabled)
                }
            }
        }
        .navigationTitle(component.name)
        .gradientTitle()
        .navigationBarTitleDisplayMode(.inline)
    }
}
