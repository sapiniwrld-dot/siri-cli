import AppKit
import WebKit

/// The page worth showing after these files changed.
public func pageToShow(changed: Set<String>, root: String) -> String? {
    func has(_ kinds: [String]) -> String? { changed.sorted().first { kinds.contains(($0 as NSString).pathExtension.lowercased()) } }
    if let page = has(["html", "htm", "svg"]) { return page }
    guard let part = has(["css", "js"]) else { return nil }
    let folder = (part as NSString).deletingLastPathComponent
    return [folder.isEmpty ? "index.html" : folder + "/index.html", "index.html"].first { FileManager.default.fileExists(atPath: root + "/" + $0) }
}

/// Blocks every web address.
@MainActor func offlineRules() async -> WKContentRuleList? {
    // These rules do not support "|", so each kind of address needs its own.
    let block = "[" + ["https?", "wss?", "ftp"].map { #"{"trigger":{"url-filter":"^\#($0):"},"action":{"type":"block"}}"# }.joined(separator: ",") + "]"
    return try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "siri-offline", encodedContentRuleList: block)
}

/// Draws a page to an image, in a separate process (`siri --render`) so that a
/// page cannot crash or freeze the chat. Web addresses are blocked.
@MainActor
public final class PageRenderer: NSObject, WKNavigationDelegate {
    private let view: WKWebView
    private let output: URL

    private init(output: URL, rules: WKContentRuleList) {
        let settings = WKWebViewConfiguration()
        settings.websiteDataStore = .nonPersistent()
        settings.userContentController.add(rules)
        view = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800), configuration: settings)
        self.output = output
    }

    public static func render(_ page: URL, in root: URL, to output: URL) async -> Bool {
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard let rules = await offlineRules() else { return false }
        let renderer = PageRenderer(output: output, rules: rules)
        renderer.view.loadFileURL(page, allowingReadAccessTo: root)
        for _ in 0..<100 where renderer.view.isLoading { try? await Task.sleep(for: .milliseconds(50)) }
        try? await Task.sleep(for: .milliseconds(400)) // let scripts and layout settle
        guard let image = try? await renderer.view.takeSnapshot(configuration: nil),
              let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data),
              let png = bitmap.representation(using: .png, properties: [:])
        else { return false }
        return (try? writePrivately(png, to: output)) != nil
    }
}

/// Colors of an image scaled to `columns` by `rows * 2` pixels.
func pixels(of file: URL, columns: Int, rows: Int) -> [[Theme.RGB]]? {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
    let height = rows * 2
    var data = [UInt8](repeating: 255, count: columns * height * 4)
    let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
        guard let context = CGContext(data: buffer.baseAddress, width: columns, height: height, bitsPerComponent: 8, bytesPerRow: columns * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: columns, height: height))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: height))
        return true
    }
    guard drawn else { return nil }
    return (0..<height).map { y in (0..<columns).map { x in
        let at = (y * columns + x) * 4
        return (Double(data[at]), Double(data[at + 1]), Double(data[at + 2]))
    } }
}
