// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import AppKit
import ImageIO
import PDFKit
import WorkshopCore

/// Decodes schematic files in the background and caches the grid's thumbnails.
actor SchematicImageLoader {
    static let shared = SchematicImageLoader()

    /// Pixels on the longer side: sharp on Retina at the grid's cell size.
    private static let thumbnailSize = 720
    private static let maxRunning = 4

    private let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 192 * 1024 * 1024
        return cache
    }()
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private init() {}

    /// A thumbnail for the grid. Nil if the file can't be shown or the task was cancelled.
    func thumbnail(for schematic: Schematic) async -> CGImage? {
        let key = schematic.filePath as NSString
        if let hit = cache.object(forKey: key) { return hit }

        await waitForTurn()
        defer { endTurn() }
        // Cells that scrolled away while waiting give up their turn here.
        guard !Task.isCancelled else { return nil }

        guard let image = await Self.decodeThumbnail(of: schematic) else { return nil }
        cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }

    /// The full image for the schematic's page. Does not wait for thumbnails.
    @concurrent
    nonisolated static func fullImage(at url: URL) async -> CGImage? {
        decodeImage(at: url, maxSize: nil)
    }

    // MARK: – Limit on parallel work

    private func waitForTurn() async {
        if running < Self.maxRunning {
            running += 1
        } else {
            await withCheckedContinuation { waiting.append($0) }
        }
    }

    /// Hands the turn to the next one waiting, so `running` stays the same.
    private func endTurn() {
        if waiting.isEmpty {
            running -= 1
        } else {
            waiting.removeFirst().resume()
        }
    }

    // MARK: – Decoding

    @concurrent
    private nonisolated static func decodeThumbnail(of schematic: Schematic) async -> CGImage? {
        guard let url = schematic.fileURL else { return nil }
        return schematic.isPDF ? renderFirstPage(of: url) : decodeImage(at: url, maxSize: thumbnailSize)
    }

    private nonisolated static func decodeImage(at url: URL, maxSize: Int?) -> CGImage? {
        // ImageIO's "thumbnail" without a size limit is the whole image, turned upright.
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if let maxSize { options[kCGImageSourceThumbnailMaxPixelSize] = maxSize }
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return image
        }
        // AppKit reads a few damaged files that ImageIO refuses.
        return NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    private nonisolated static func renderFirstPage(of url: URL) -> CGImage? {
        guard let document = PDFDocument(url: url), let page = document.page(at: 0) else { return nil }
        let size = CGSize(width: thumbnailSize, height: thumbnailSize)
        // The page is drawn only when the image is read, and a page without its document is blank.
        return withExtendedLifetime(document) {
            page.thumbnail(of: size, for: .cropBox).cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
    }
}

extension Schematic {
    var isPDF: Bool { fileType.lowercased() == "pdf" }
}
