import Foundation
import NexusCore

// The model provider layer (OPN-120): one interface for every model OpenNexus can use.
// Apple's on-device model is the default and conforms like the rest; other providers are
// opt-in (D-0.6 providers). A provider streams events for a conversation; `ProviderEngine`
// turns that into the features (`AIEngine`), and `AIRouter` picks the provider for each
// request, refusing cloud providers for a document set to use only on-device AI.

/// A provider's identity, as settings store it ("apple", "openai", or a user's own id).
public struct ProviderID: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }

    public static let apple: ProviderID = "apple"
}

/// Where a provider's model runs, which decides what the privacy rules allow.
public enum ProviderLocality: String, Codable, Sendable {
    /// In this process (Apple's on-device model).
    case onDevice
    /// A server on this Mac (`localhost`, `127.0.0.1`, `::1`): Ollama, LM Studio. OpenNexus
    /// sends nothing further; it can't see whether the server does. A model the server marks
    /// as a cloud model is `remote` (D742).
    case loopback
    /// Anywhere else. Masked first, and refused for a document set to use only on-device AI.
    case remote

    public var leavesDevice: Bool { self == .remote }
}

// Tool schemas are NexusCore's `JSONValue`, written like the JSON they become.
extension JSONValue {
    /// The Foundation form `JSONSerialization` writes. Whole numbers are written as integers.
    public var foundation: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let d): return d == d.rounded() && abs(d) < 1e15 ? Int(d) as Any : d as Any
        case .string(let s): return s
        case .array(let a): return a.map(\.foundation)
        case .object(let o): return o.mapValues(\.foundation)
        }
    }

    /// A JSON Schema object with these properties, all required, and no others.
    public static func schema(_ properties: [String: JSONValue]) -> JSONValue {
        .object([
            "type": "object", "properties": .object(properties),
            "required": .array(properties.keys.sorted().map { .string($0) }), "additionalProperties": false,
        ])
    }

    public static func text(_ description: String) -> JSONValue {
        .object(["type": "string", "description": .string(description)])
    }

    public static func integer(description: String, in range: ClosedRange<Int>) -> JSONValue {
        .object([
            "type": "integer", "description": .string(description),
            "minimum": .number(Double(range.lowerBound)), "maximum": .number(Double(range.upperBound)),
        ])
    }

    public static func list(of items: JSONValue, description: String, count: ClosedRange<Int>) -> JSONValue {
        .object([
            "type": "array", "description": .string(description), "items": items,
            "minItems": .number(Double(count.lowerBound)), "maxItems": .number(Double(count.upperBound)),
        ])
    }
}

/// A tool the model may call (the 0.8 agent's map tools, or a feature's forced answer).
public struct ToolSpec: Equatable, Sendable {
    public var name: String
    public var description: String
    /// A JSON Schema object for the arguments.
    public var parameters: JSONValue

    public init(name: String, description: String, parameters: JSONValue) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }
}

public enum ToolChoice: Equatable, Sendable {
    /// The model decides.
    case auto
    /// The model must call one of the tools.
    case required
    /// The model must call this tool.
    case named(String)
    /// No tool calls.
    case none
}

/// A call the model made: `arguments` is the JSON text it wrote (check it before use).
public struct ToolCall: Equatable, Sendable {
    public var id: String
    public var name: String
    public var arguments: String

    public init(id: String, name: String, arguments: String) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }

    /// The arguments as a JSON object, or nil when they aren't one.
    public var object: [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any]
    }
}

/// One turn of a conversation.
public struct ModelMessage: Equatable, Sendable {
    public enum Role: String, Sendable {
        case user, assistant
        /// A tool's result, answering `toolCallID`.
        case tool
    }

    public var role: Role
    public var text: String
    /// An assistant turn's tool calls.
    public var toolCalls: [ToolCall]
    /// A tool turn: the call it answers.
    public var toolCallID: String?
    /// A tool turn whose tool failed.
    public var isError: Bool

    public init(
        role: Role, text: String, toolCalls: [ToolCall] = [], toolCallID: String? = nil, isError: Bool = false
    ) {
        self.role = role
        self.text = text
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
        self.isError = isError
    }

    public static func user(_ text: String) -> ModelMessage { ModelMessage(role: .user, text: text) }
    public static func assistant(_ text: String, toolCalls: [ToolCall] = []) -> ModelMessage {
        ModelMessage(role: .assistant, text: text, toolCalls: toolCalls)
    }
    public static func toolResult(_ id: String, _ text: String, isError: Bool = false) -> ModelMessage {
        ModelMessage(role: .tool, text: text, toolCallID: id, isError: isError)
    }
}

/// What a provider is asked.
public struct ModelRequest: Equatable, Sendable {
    public var system: String
    public var messages: [ModelMessage]
    public var tools: [ToolSpec]
    public var toolChoice: ToolChoice
    /// The longest answer, in tokens.
    public var maxTokens: Int
    /// The answer's text is to be one JSON object (a structured answer from a model without
    /// tools, or one that ignores them): the guard restores it whole, at the end, string by
    /// string inside the object, so an original with a quote keeps it valid (OPN-317). Sent to
    /// no provider.
    public var expectsJSON: Bool

    public init(
        system: String, messages: [ModelMessage], tools: [ToolSpec] = [], toolChoice: ToolChoice = .auto,
        maxTokens: Int = 4096, expectsJSON: Bool = false
    ) {
        self.system = system
        self.messages = messages
        self.tools = tools
        self.toolChoice = toolChoice
        self.maxTokens = maxTokens
        self.expectsJSON = expectsJSON
    }
}

public enum FinishReason: Equatable, Sendable {
    case stop
    /// The answer reached `maxTokens` (or the context window) and was cut short.
    case length
    case toolCalls
    case refused
    case other(String)
}

/// What a provider's stream carries. Text comes as deltas (not the whole answer so far);
/// a tool call comes whole, once its arguments are complete.
public enum ModelEvent: Equatable, Sendable {
    case text(String)
    case toolCall(ToolCall)
    case usage(input: Int?, output: Int?)
    /// How many items (distinct emails, keys, names, phone numbers, custom matches) the guard
    /// masked in this request before it left the device: the first event of every request to
    /// a provider off the device, and only from the guard (`GuardedProvider`), which drops
    /// any a provider sends. A count only, never the masked text.
    case masked(Int)
    /// The last event of a stream that ended well.
    case finished(FinishReason)
}

/// Every way a provider can fail, typed so features can explain it in a line. Rate and
/// usage limits can arrive before the answer or in the middle of it.
public enum ProviderError: Error, Equatable, Sendable, LocalizedError {
    /// No key is stored for a provider that needs one.
    case noKey
    /// The provider refused the key (401, 403).
    case badKey
    /// Too many requests: wait and try again (429). Seconds, when the provider says.
    case rateLimited(retryAfter: Int?)
    /// The account's quota, balance or spend limit is used up (402, a quota 429).
    case usageLimit(String)
    /// The map and the conversation are too long for this model.
    case contextTooLong
    /// The provider is overloaded (503, 529).
    case overloaded
    /// The provider failed (5xx).
    case server(Int)
    /// The provider refused the request as written (400, 404, 422).
    case badRequest(String)
    /// The answer stopped early or wasn't in the provider's format.
    case malformedStream(String)
    /// The answer had none of what the feature asked for.
    case unusableAnswer
    /// The answer was larger than OpenNexus reads (a line over 1 MB, an answer over 16 MB).
    case answerTooLarge
    /// The provider's host isn't on the allow-list (a user-entered address not yet allowed).
    case hostNotAllowed(String)
    /// The document is set to use only on-device AI (OPN-126), so cloud providers are refused.
    case localOnly
    /// The same, for a model that a server on this device runs in the cloud (D742).
    case localOnlyCloudModel
    /// The same, for a model on a server on this device whose listing couldn't be read, so
    /// OpenNexus can't tell whether it runs in the cloud (D753).
    case localOnlyUncheckedModel
    /// A provider made for one document was offered to another document's router
    /// (OPN-315): refused, never used.
    case wrongDocument
    /// The provider was turned off in Settings › AI after it was chosen (OPN-125): nothing
    /// is sent to it.
    case providerOff
    /// No consent is recorded for this provider, or it was given for an older consent text
    /// or another host (OPN-125, `ProviderConsent`): nothing is sent until it's given again.
    case noConsent
    /// The model can't do what the request needs (tools on Apple's model, say).
    case unsupported(String)
    /// No answer at all: offline, the server isn't running, TLS failed.
    case unreachable(String)
    /// The provider stopped answering: nothing arrived for a minute, or the whole answer
    /// took longer than ten minutes (`ProviderTimeouts`).
    case timedOut
    /// The ChatGPT plan route refused the request, for a documented reason (OPN-130).
    case plan(PlanRefusal)

    /// The request was refused because it has to stay on this device: the document's lock, or a
    /// request nobody asked for (D737).
    package var staysOnDevice: Bool {
        switch self {
        case .localOnly, .localOnlyCloudModel, .localOnlyUncheckedModel: true
        default: false
        }
    }

    /// The line people see. In the catalog like the rest of the interface's text (OPN-345),
    /// except what a provider says itself.
    public var errorDescription: String? {
        switch self {
        case .noKey: CoreText.t("Add an API key for this provider in Settings › AI.")
        case .badKey: CoreText.t("The provider didn’t accept the API key. Check it in Settings › AI.")
        case .rateLimited(let s?): CoreText.f("Too many requests. Try again in %@ seconds.", "\(s)")
        case .rateLimited(nil): CoreText.t("Too many requests. Try again in a moment.")
        case .usageLimit: CoreText.t("This account has reached its usage limit with the provider.")
        case .contextTooLong:
            CoreText.t("The map is too long for this model. Try Quick depth or a smaller branch.")
        case .overloaded: CoreText.t("The provider is busy. Try again in a moment.")
        case .server(let s): CoreText.f("The provider had a problem (%@). Try again in a moment.", "\(s)")
        case .badRequest(let why):
            why.isEmpty
                ? CoreText.t("The provider refused the request.")
                : CoreText.f("The provider refused the request: %@", why)
        case .malformedStream: CoreText.t("The answer stopped early. Try again.")
        case .unusableAnswer: CoreText.t("The model’s answer couldn’t be used. Try again.")
        case .answerTooLarge: CoreText.t("The answer was too large to read.")
        case .hostNotAllowed(let h): CoreText.f("%@ isn’t allowed yet. Allow it in Settings › AI.", h)
        case .localOnly:
            CoreText.t("AI for this document uses only on-device models, so cloud providers are off for it.")
        case .localOnlyCloudModel:
            CoreText.t(
                "This model runs in the cloud, so it’s off for this document, which uses only on-device AI.")
        case .localOnlyUncheckedModel:
            CoreText.t(
                "OpenNexus couldn’t check where this model runs, so it’s off for this document, which uses only on-device AI."
            )
        case .wrongDocument: CoreText.t("This provider was set up for another document.")
        case .providerOff: CoreText.t("This provider is turned off in Settings › AI.")
        case .noConsent: CoreText.t("You haven’t agreed to send AI requests to this provider yet.")
        case .unsupported(let what): CoreText.f("This model can’t %@.", what)
        case .unreachable(let why): CoreText.f("Couldn’t reach the provider: %@", why)
        case .timedOut: CoreText.t("The provider stopped answering. Try again.")
        case .plan(let why): why.message
        }
    }

    /// What a request off this device meets while the network, or its AI switch, is off
    /// (D550): the gate's refusal (`GatedTransport`), and the guard's, which comes first.
    public static let networkOff = ProviderError.unreachable("the network is off in Settings › Privacy & Data")
}

/// A model OpenNexus can use. Apple's on-device model conforms (`AppleEngine`), and so does
/// `GuardedProvider`, the only form in which other providers leave NexusAI.
public protocol ModelProvider: Sendable {
    var id: ProviderID { get }
    /// The name people see ("Apple on-device", "DeepSeek").
    var name: String { get }
    var locality: ProviderLocality { get }
    var capabilities: AICapabilities { get }
    var availability: AIAvailability { get }
    /// The answer as it's written. Cancelling the consumer cancels the request.
    func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error>
}

extension ModelProvider {
    /// The whole answer: its text and tool calls.
    public func collect(_ request: ModelRequest) async throws -> (text: String, toolCalls: [ToolCall]) {
        var text = ""
        var calls: [ToolCall] = []
        for try await e in stream(request) {
            switch e {
            case .text(let t): text += t
            case .toolCall(let c): calls.append(c)
            default: break
            }
        }
        return (text, calls)
    }
}
