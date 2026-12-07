// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import AppKit
import PDFKit
import SwiftUI
import WorkshopCore

struct SchematicsView: View {
    @Environment(WorkshopStore.self) private var store
    @State private var search = ""
    @State private var category = ""

    private var filtered: [Schematic] {
        store.schematics.filter { schematic in
            (category.isEmpty || schematic.categoryFolder == category) &&
            (search.isEmpty ||
             ([schematic.fileName, schematic.categoryFolder, schematic.effectType ?? ""] + (schematic.tags ?? []))
                .contains { $0.localizedCaseInsensitiveContains(search) })
        }
    }

    var body: some View {
        let shown = filtered

        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 260), spacing: 12)], spacing: 12) {
                ForEach(shown) { schematic in
                    NavigationLink(value: schematic) { SchematicGridCell(schematic: schematic) }
                        .buttonStyle(.plain)
                }
            }
            .padding()
        }
        .overlay {
            if store.schematics.isEmpty {
                ContentUnavailableView("No Schematics", systemImage: AppSection.schematics.systemImage,
                    description: Text("""
                        Schematics are added when the app is built. Run generate_native_index.py and \
                        package_schematics.py, then build again. README.md has the steps.
                        """))
            } else if shown.isEmpty {
                ContentUnavailableView {
                    Label("No Matching Schematics", systemImage: "magnifyingglass")
                } description: {
                    Text("No schematic matches the search and category.")
                } actions: {
                    Button("Show All Schematics") {
                        search = ""
                        category = ""
                    }
                }
            }
        }
        .navigationTitle("Schematics")
        .navigationSubtitle("\(shown.count) schematic\(shown.count == 1 ? "" : "s")")
        .searchable(text: $search, prompt: "Name, category or effect")
        .toolbar {
            ToolbarItem {
                Picker("Category", selection: $category) {
                    Text("All Categories").tag("")
                    ForEach(Set(store.schematics.map(\.categoryFolder)).sorted(), id: \.self) { Text($0).tag($0) }
                }
            }
        }
    }
}

private extension Schematic {
    var title: String { (fileName as NSString).deletingPathExtension }
}

// MARK: – Grid cell

private struct SchematicGridCell: View {
    let schematic: Schematic

    @State private var thumbnail: CGImage?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                Rectangle().fill(.quaternary)
                if let thumbnail {
                    // White like paper: transparent drawings have black lines.
                    Image(decorative: thumbnail, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .background(.white)
                        .padding(4)
                } else if failed {
                    Label("No preview", systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(height: 160)

            VStack(alignment: .leading, spacing: 4) {
                Text(schematic.title)
                    .fontWeight(.medium)
                    .lineLimit(2, reservesSpace: true)
                HStack(spacing: 6) {
                    Badge(text: schematic.fileType.uppercased())
                    Text(schematic.categoryFolder)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(8)
        }
        .background(.background.secondary)
        .clipShape(.rect(cornerRadius: 10))
        .contentShape(.rect)
        .help(schematic.title)
        .task(id: schematic.filePath) {
            let image = await SchematicImageLoader.shared.thumbnail(for: schematic)
            // A cell that scrolled away is cancelled, not failed.
            guard !Task.isCancelled else { return }
            thumbnail = image
            failed = image == nil
        }
        .contextMenu {
            if let url = schematic.fileURL {
                Button("Open in Default App") { NSWorkspace.shared.open(url) }
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
    }
}

// MARK: – Schematic page

struct SchematicDetailView: View {
    let schematic: Schematic

    private enum Content {
        case loading, missing, unreadable
        case image(CGImage)
        case pdf(PDFDocument)
    }

    @State private var content = Content.loading
    /// Relative to fitting the window: 1 = fit, 2 = twice that.
    @State private var zoom: CGFloat = 1
    private let zoomRange: ClosedRange<CGFloat> = 0.25...8

    var body: some View {
        Group {
            switch content {
            case .loading:
                ProgressView()
            case .missing:
                ContentUnavailableView("File Not in the App", systemImage: "exclamationmark.triangle",
                    description: Text("Run pipeline/tools/package_schematics.py and build the app again to add “\(schematic.fileName)”."))
            case .unreadable:
                ContentUnavailableView("Can't Show This File", systemImage: "exclamationmark.triangle",
                    description: Text("“\(schematic.fileName)” may be damaged."))
            case .image(let image):
                SchematicImageViewer(image: image, title: schematic.title, zoom: $zoom, zoomRange: zoomRange)
            case .pdf(let document):
                SchematicPDFViewer(document: document, zoom: $zoom)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(schematic.title)
        .toolbar {
            ToolbarItemGroup {
                Button("Zoom Out", systemImage: "minus.magnifyingglass") { setZoom(zoom / 1.4) }
                    .keyboardShortcut("-")
                    .help("Zoom out (⌘−)")
                    .disabled(zoom <= zoomRange.lowerBound)
                Text(zoom, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                    .frame(minWidth: 48)
                    .help("Zoom; 100% fits the window")
                Button("Zoom In", systemImage: "plus.magnifyingglass") { setZoom(zoom * 1.4) }
                    .keyboardShortcut("=")
                    .help("Zoom in (⌘=)")
                    .disabled(zoom >= zoomRange.upperBound)
                Button("Fit to Window", systemImage: "arrow.down.right.and.arrow.up.left") { zoom = 1 }
                    .keyboardShortcut("0")
                    .help("Fit to window (⌘0)")
            }
            if let url = schematic.fileURL {
                ToolbarItemGroup {
                    Button("Open in Default App", systemImage: "arrow.up.forward.app") {
                        NSWorkspace.shared.open(url)
                    }
                    .help("Open in the default app")
                    Button("Reveal in Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .help("Reveal in Finder")
                }
            }
        }
        .task { await load() }
    }

    private func setZoom(_ value: CGFloat) {
        // Steps of 1.4 don't land exactly on 1, which is what keeps the page fitted.
        zoom = abs(value - 1) < 0.01 ? 1 : value.clamped(to: zoomRange)
    }

    private func load() async {
        guard case .loading = content else { return }
        guard let url = schematic.fileURL else {
            content = .missing
            return
        }
        if schematic.isPDF {
            if let document = PDFDocument(url: url), document.pageCount > 0 {
                content = .pdf(document)
            } else {
                content = .unreadable
            }
        } else {
            let image = await SchematicImageLoader.fullImage(at: url)
            content = image.map(Content.image) ?? .unreadable
        }
    }
}

private extension CGFloat {
    func clamped(to range: ClosedRange<CGFloat>) -> CGFloat {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}

private struct SchematicImageViewer: View {
    let image: CGImage
    let title: String
    @Binding var zoom: CGFloat
    let zoomRange: ClosedRange<CGFloat>

    /// Total magnification of the pinch in progress. Returns to 1 by itself,
    /// also when the system cancels the gesture.
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        GeometryReader { window in
            let size = CGSize(width: max(1, image.width), height: max(1, image.height))
            let fit = min(max(1, window.size.width - 32) / size.width,
                          max(1, window.size.height - 32) / size.height)
            let scale = fit * (zoom * pinch).clamped(to: zoomRange)

            ScrollView([.horizontal, .vertical]) {
                Image(image, scale: 1, label: Text(title))
                    .resizable()
                    .frame(width: size.width * scale, height: size.height * scale)
                    .background(.white)
                    .padding(16)
                    .frame(minWidth: window.size.width, minHeight: window.size.height)
            }
            .defaultScrollAnchor(.center)
            .gesture(
                MagnifyGesture()
                    .updating($pinch) { value, pinch, _ in pinch = value.magnification }
                    .onEnded { zoom = (zoom * $0.magnification).clamped(to: zoomRange) }
            )
        }
    }
}

/// PDFKit's viewer: sharp at any zoom, and shows every page.
private struct SchematicPDFViewer: NSViewRepresentable {
    let document: PDFDocument
    @Binding var zoom: CGFloat

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        // Continuous mode fits only the width, so a single page gets its own mode.
        view.displayMode = document.pageCount == 1 ? .singlePage : .singlePageContinuous
        view.backgroundColor = .windowBackgroundColor
        view.document = document
        // PDFKit's own limit of 5 is too low for 8 times fit. Setting it turns
        // autoScales off, so that comes last.
        view.maxScaleFactor = 40
        view.autoScales = true
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.scaleChanged),
            name: .PDFViewScaleChanged, object: view)
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        context.coordinator.apply($zoom, to: view)
    }

    static func dismantleNSView(_ view: PDFView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
    }

    func makeCoordinator() -> Coordinator { Coordinator(zoom: $zoom) }

    /// Keeps `zoom` and the view's scale the same, also when the user pinches.
    @MainActor
    final class Coordinator: NSObject {
        private var zoom: Binding<CGFloat>
        /// The zoom the view shows now.
        private var shown: CGFloat = 1
        private var isApplying = false

        init(zoom: Binding<CGFloat>) { self.zoom = zoom }

        func apply(_ zoom: Binding<CGFloat>, to view: PDFView) {
            self.zoom = zoom
            let wanted = zoom.wrappedValue
            guard wanted != shown else { return }
            shown = wanted
            isApplying = true
            defer { isApplying = false }
            if wanted == 1 {
                view.autoScales = true   // also follows window resizes
            } else {
                view.scaleFactor = view.scaleFactorForSizeToFit * wanted
            }
        }

        @objc func scaleChanged(_ notification: Notification) {
            // With autoScales on, the view is following the window, not a pinch.
            guard !isApplying, let view = notification.object as? PDFView, !view.autoScales else { return }
            let fit = view.scaleFactorForSizeToFit
            guard fit > 0, abs(view.scaleFactor / fit - shown) > 0.01 else { return }
            shown = view.scaleFactor / fit
            // Later, because this can run while SwiftUI is updating its views.
            let (zoom, shown) = (zoom, shown)
            Task { zoom.wrappedValue = shown }
        }
    }
}
