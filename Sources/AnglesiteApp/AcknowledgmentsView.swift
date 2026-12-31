// Sources/AnglesiteApp/AcknowledgmentsView.swift
import SwiftUI
import AnglesiteCore

/// The "Open Source Acknowledgments…" window (App menu, next to About). Two-pane: a searchable
/// list grouped by ``AttributionSource`` on the left, the selected package's full license text
/// on the right.
struct AcknowledgmentsView: View {
    @State private var model = AcknowledgmentsViewModel()

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selection) {
                SourceCodeSection(source: .current)
                ForEach(AttributionSource.allCases, id: \.self) { source in
                    Section(source.displayName) {
                        if model.unavailableSources.contains(source) {
                            Text("Acknowledgments unavailable for this source.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(model.filtered(source)) { attribution in
                                VStack(alignment: .leading) {
                                    Text(attribution.name)
                                    Text(attribution.version)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .accessibilityElement(children: .combine)
                                .accessibilityLabel(
                                    "\(attribution.name), version \(attribution.version), \(attribution.licenseSPDXId ?? "custom license")"
                                )
                                .tag(SelectedAttribution(source: source, id: attribution.id))
                            }
                        }
                    }
                }
                if !model.filteredPhotos.isEmpty { PhotoCreditsSection(photos: model.filteredPhotos) }
            }
            .searchable(text: $model.searchText)
            .navigationTitle("Acknowledgments")
        } detail: {
            if let selection = model.selection, let attribution = model.attribution(withID: selection) {
                AcknowledgmentDetailView(attribution: attribution)
            } else {
                ContentUnavailableView("Select a package to view its license.", systemImage: "doc.text")
            }
        }
        .task { await model.loadAll() }
        .frame(minWidth: 640, minHeight: 420)
    }
}

/// Where this version's complete source code is published (#2231). The app statically links
/// LGPL-2.1+ code (LibXDiff, inside libgit2), so recipients need to be able to find the source
/// they'd rebuild it from; ``AppSourceCode`` links a released build to its exact revision.
private struct SourceCodeSection: View {
    let source: AppSourceCode

    var body: some View {
        Section("Source Code") {
            Text("Anglesite is open source. The complete source code for this version, including the libgit2 and LibXDiff code built into it, is published on GitHub with instructions for rebuilding it.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if source.isExactBuild {
                Link("View Source Code for This Version", destination: source.url)
            } else {
                Link("View Source Code on GitHub", destination: source.url)
            }
        }
    }
}

/// The photos in the New Site window, each with its author and license.
private struct PhotoCreditsSection: View {
    let photos: [StarterPhotoCredit]

    var body: some View {
        Section("Photos for New Sites") {
            Text("The photos are cropped and made smaller.")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(photos) { photo in
                VStack(alignment: .leading) {
                    if let source = photo.source {
                        Link(photo.title, destination: source)
                    } else {
                        Text(photo.title)
                    }
                    Text(photo.author)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let license = photo.licenseURL {
                        Link(photo.license, destination: license).font(.caption)
                    } else {
                        Text(photo.license).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

private struct AcknowledgmentDetailView: View {
    let attribution: OSSAttribution

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(attribution.name)
                    .font(.title2.bold())
                Text(attribution.version)
                    .foregroundStyle(.secondary)
                Text(attribution.licenseSPDXId ?? "Custom License")
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(.secondary.opacity(0.15), in: Capsule())
                if let homepage = attribution.homepage, let url = URL(string: homepage) {
                    Link("View homepage", destination: url)
                }
                Divider()
                Text(attribution.licenseText)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
