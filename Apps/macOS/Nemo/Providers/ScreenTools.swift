import AppKit
import OSLog
import NemoCore
import Vision

/// Color picker and on-screen text recognition, both copying their result.
@MainActor
enum ScreenTools {
    nonisolated private static let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "ScreenTools")
    private static var sampler: NSColorSampler?

    /// Shows the system magnifier; the picked color is copied as `#RRGGBB`.
    static func pickColor() {
        let sampler = NSColorSampler()
        Self.sampler = sampler
        sampler.show { color in
            MainActor.assumeIsolated {
                Self.sampler = nil
                guard let rgb = color?.usingColorSpace(.sRGB) else { return }
                let hex = ColorFormatter.hex(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(hex, forType: .string)
                HUD.show("Copied \(hex)", symbol: "eyedropper")
            }
        }
    }

    /// Lets the user drag a screen region and recognizes its text with Vision; nil if they cancel.
    /// Requires Screen Recording permission; macOS asks the first time.
    static func captureTextString() async -> String? {
        let url = FileManager.default.temporaryDirectory.appending(path: "nemo-ocr-\(UUID().uuidString).png")
        return await Task.detached(priority: .userInitiated) { () -> String? in
            defer { try? FileManager.default.removeItem(at: url) }
            guard (try? ProcessRunner.run("/usr/sbin/screencapture", ["-i", "-x", url.path(percentEncoded: false)], timeout: 120)) != nil,
                  FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
            return recognize(url)
        }.value
    }

    /// Captures a screen region's text and copies it.
    static func captureText() {
        Task {
            guard let text = await captureTextString() else { return } // Cancelled with Esc.
            if text.isEmpty {
                HUD.show("No text found", symbol: "text.viewfinder")
                return
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            HUD.show("Copied text", symbol: "text.viewfinder")
        }
    }

    private nonisolated static func recognize(_ url: URL) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        do {
            try VNImageRequestHandler(url: url).perform([request])
        } catch {
            logger.error("Text recognition failed: \(error.localizedDescription, privacy: .public)")
            return ""
        }
        return (request.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
    }
}
