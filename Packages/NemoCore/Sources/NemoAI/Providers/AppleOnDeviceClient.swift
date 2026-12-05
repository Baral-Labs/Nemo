import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Renders a conversation as one prompt, for backends that take a single prompt per session.
enum TranscriptFlattener {
    /// Longest tool result carried into the flattened history.
    static let maxToolResultLength = 4_000

    /// `includeTools` keeps earlier tool calls and results, for providers that start every prompt
    /// without memory of the previous ones (Copilot).
    static func prompt(for request: ChatRequest, includeSystem: Bool, includeTools: Bool = false) -> String {
        let conversation = request.conversation.filter {
            $0.role == .user || $0.role == .assistant || (includeTools && $0.role == .tool)
        }
        let system = includeSystem ? request.combinedSystem : nil
        guard let last = conversation.last else { return system ?? "" }
        if conversation.count == 1, system == nil { return last.textWithInlinedFiles }
        var sections: [String] = []
        if let system { sections.append("<instructions>\n\(system)\n</instructions>") }
        let earlier = conversation.dropLast()
        if !earlier.isEmpty {
            let names = Dictionary(earlier.flatMap(\.toolCalls).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            let lines = earlier.compactMap { message -> String? in
                switch message.role {
                case .tool:
                    var result = message.content
                    if result.count > maxToolResultLength { result = String(result.prefix(maxToolResultLength)) + "…(truncated)" }
                    let name = message.toolCallID.flatMap { names[$0] } ?? "tool"
                    return "Tool result (\(name)):\n<tool_result>\n\(result)\n</tool_result>"
                case .assistant:
                    let calls = includeTools ? message.toolCalls.map { "[Called \($0.name) with \($0.arguments.isEmpty ? "{}" : $0.arguments)]" } : []
                    let body = ([message.textWithInlinedFiles] + calls).filter { !$0.isEmpty }.joined(separator: "\n")
                    return body.isEmpty ? nil : "Assistant: \(body)"
                default:
                    return "User: \(message.textWithInlinedFiles)"
                }
            }
            sections.append("<conversation>\n\(lines.joined(separator: "\n\n"))\n</conversation>")
            sections.append("Continue the conversation. Reply to this latest message from the user:")
        }
        sections.append(last.textWithInlinedFiles)
        return sections.joined(separator: "\n\n")
    }
}

/// Apple Intelligence's on-device foundation model (macOS 26+ / iOS 26+). Nothing leaves the device.
public enum AppleOnDevice {
    public static let modelID = "apple-on-device"

    /// nil when available; otherwise a human-readable reason.
    public static var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(macOS 26, iOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return nil
            case .unavailable(.deviceNotEligible): return "This Mac doesn't support Apple Intelligence."
            case .unavailable(.appleIntelligenceNotEnabled): return "Turn on Apple Intelligence in System Settings."
            case .unavailable(.modelNotReady): return "Apple Intelligence is still downloading its model."
            case .unavailable: return "Apple Intelligence is unavailable."
            }
        }
        #endif
        return "Apple Intelligence requires macOS 26 or later."
    }

    public static var isAvailable: Bool { unavailableReason == nil }
}

public struct AppleOnDeviceClient: AIClient {
    public init() {}

    public func listModels() async throws -> [AIModelInfo] {
        [AIModelInfo(id: AppleOnDevice.modelID, displayName: "Apple on-device model")]
    }

    public func stream(_ request: ChatRequest) -> AsyncThrowingStream<AIStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            if let reason = AppleOnDevice.unavailableReason {
                continuation.finish(throwing: AIError.unavailable(reason))
                return
            }
            #if canImport(FoundationModels)
            if #available(macOS 26, iOS 26, *) {
                let task = Task {
                    do {
                        let tools = AppleToolBridge.tools(for: request.tools, output: continuation)
                        let session = LanguageModelSession(tools: tools, instructions: request.combinedSystem)
                        var options = GenerationOptions()
                        options.temperature = request.temperature
                        options.maximumResponseTokens = request.maxTokens
                        let prompt = TranscriptFlattener.prompt(for: request, includeSystem: false,
                                                                includeTools: !request.tools.isEmpty)
                        var emitted = ""
                        for try await snapshot in session.streamResponse(to: prompt, options: options) {
                            let content = snapshot.content
                            if content.hasPrefix(emitted) {
                                let delta = String(content.dropFirst(emitted.count))
                                if !delta.isEmpty { continuation.yield(.text(delta)) }
                            } else {
                                continuation.yield(.text(content))
                            }
                            emitted = content
                        }
                        continuation.yield(.done(stopReason: "end_turn"))
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: AIError.provider(error.localizedDescription))
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
            #endif
        }
    }
}
