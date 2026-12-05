import Foundation
import ImageIO
import Vision

/// Reads the text in an image with Vision. Blocking: call it off the main thread.
enum VisionTextRecognizer {
    /// Holds the running request so cancelling the surrounding task can stop it mid-image.
    final class Handle: @unchecked Sendable {
        private let lock = NSLock()
        private var request: VNRecognizeTextRequest?
        private var cancelled = false

        fileprivate func begin(_ request: VNRecognizeTextRequest) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !cancelled else { return false }
            self.request = request
            return true
        }

        func cancel() {
            lock.lock()
            defer { lock.unlock() }
            cancelled = true
            request?.cancel()
        }
    }

    enum Failure: Error { case unreadable, cancelled }

    /// The recognised lines joined by newlines (empty when the image has no text).
    static func recognizeText(at url: URL, handle: Handle) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        guard handle.begin(request) else { throw Failure.cancelled }
        do {
            try VNImageRequestHandler(url: url, options: [:]).perform([request])
        } catch {
            if (error as NSError).domain == VNErrorDomain, (error as NSError).code == VNErrorCode.requestCancelled.rawValue {
                throw Failure.cancelled
            }
            throw Failure.unreadable
        }
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return lines.joined(separator: "\n")
    }
}
