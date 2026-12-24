import Foundation

@testable import NexusAI

/// Recorded provider responses, in each API's documented wire format (sources in
/// docs/plans/0.6-providers-core.md). `RecordedTransport` cuts them into small pieces, so
/// events and characters straddle the pieces as they do on the network.
enum Fixtures {
    // MARK: OpenAI Chat Completions (also DeepSeek, Kimi, OpenRouter, Ollama, LM Studio)

    static let openAIText = """
        data: {"id":"c1","object":"chat.completion.chunk","created":1,"model":"m","choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":null}]}

        data: {"id":"c1","object":"chat.completion.chunk","created":1,"model":"m","choices":[{"index":0,"delta":{"content":"Hello"},"finish_reason":null}]}

        data: {"id":"c1","object":"chat.completion.chunk","created":1,"model":"m","choices":[{"index":0,"delta":{"content":", wörld"},"finish_reason":null}]}

        data: {"id":"c1","object":"chat.completion.chunk","created":1,"model":"m","choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}

        data: {"id":"c1","object":"chat.completion.chunk","created":1,"model":"m","choices":[],"usage":{"prompt_tokens":12,"completion_tokens":3,"total_tokens":15}}

        data: [DONE]


        """

    /// A text answer streamed in exactly these pieces.
    static func openAIDeltas(_ pieces: [String]) -> String {
        pieces.map { #"data: {"choices":[{"index":0,"delta":{"content":"# + json($0) + "}}]}\n\n" }.joined()
            + #"data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"# + "\n\ndata: [DONE]\n\n"
    }

    /// Ideas, one per line, as a numbered and bulleted list.
    static let openAIIdeas = """
        data: {"choices":[{"index":0,"delta":{"content":"1. Pricing pa"}}]}

        data: {"choices":[{"index":0,"delta":{"content":"ge\\n2. Onboarding\\n- "}}]}

        data: {"choices":[{"index":0,"delta":{"content":"Churn risks."}}]}

        data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}

        data: [DONE]


        """

    /// A tool call whose arguments arrive in pieces; the id and name come only first.
    static func openAIToolCall(_ name: String, _ arguments: String) -> String {
        let pieces = stride(from: 0, to: arguments.count, by: 9).map { i -> String in
            let start = arguments.index(arguments.startIndex, offsetBy: i)
            let end = arguments.index(start, offsetBy: min(9, arguments.count - i))
            return String(arguments[start..<end])
        }
        var out =
            #"data: {"choices":[{"index":0,"delta":{"role":"assistant","content":null,"tool_calls":[{"index":0,"id":"call_abc","type":"function","function":{"name":""#
            + name + #"","arguments":""}}]}}]}"# + "\n\n"
        for p in pieces {
            out +=
                #"data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"#
                + json(p) + "}}]}}]}\n\n"
        }
        out += #"data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}"# + "\n\ndata: [DONE]\n\n"
        return out
    }

    /// OpenRouter's mid-stream error: HTTP 200, then an error object and finish reason "error".
    static let openRouterMidStreamLimit = """
        : OPENROUTER PROCESSING

        data: {"choices":[{"index":0,"delta":{"content":"Partial"}}]}

        data: {"error":{"code":429,"message":"Rate limit exceeded"},"choices":[{"index":0,"delta":{"content":""},"finish_reason":"error"}]}


        """

    static let openAICutOff = """
        data: {"choices":[{"index":0,"delta":{"content":"Half an ans"}}]}


        """

    static let openAIMalformed = """
        data: {"choices":[{"index":0,"delta":{"content":"ok"}}]}

        data: {"choices":[{"index":0,"delta":{"content":

        data: [DONE]


        """

    static let openAI401 =
        #"{"error":{"message":"Incorrect API key provided: sk-te****","type":"invalid_request_error","code":"invalid_api_key"}}"#
    static let openAIQuota =
        #"{"error":{"message":"You exceeded your current quota, please check your plan and billing details.","type":"insufficient_quota","code":"insufficient_quota"}}"#
    static let openAIRate =
        #"{"error":{"message":"Rate limit reached for requests","type":"requests","code":"rate_limit_exceeded"}}"#
    static let openAIContext =
        #"{"error":{"message":"This model's maximum context length is 128000 tokens.","type":"invalid_request_error","code":"context_length_exceeded"}}"#
    static let deepSeek402 =
        #"{"error":{"message":"Insufficient Balance","type":"unknown_error","param":null,"code":"invalid_request_error"}}"#

    // MARK: Anthropic Messages

    /// The tool-use stream from Anthropic's streaming documentation, verbatim.
    static let anthropicToolUse = """
        event: message_start
        data: {"type":"message_start","message":{"id":"msg_014p7gG3wDgGV9EUtLvnow3U","type":"message","role":"assistant","model":"claude-opus-5","stop_sequence":null,"usage":{"input_tokens":472,"output_tokens":2},"content":[],"stop_reason":null}}

        event: content_block_start
        data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

        event: ping
        data: {"type": "ping"}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Okay"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":","}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":" let"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"'s"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":" check"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":" the"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":" weather"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":" for"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":" San"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":" Francisco"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":","}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":" CA"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":":"}}

        event: content_block_stop
        data: {"type":"content_block_stop","index":0}

        event: content_block_start
        data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_01T1x1fJ34qAmk2tNTrN7Up6","name":"get_weather","input":{}}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":""}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\\"location\\":"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":" \\"San"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":" Francisc"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"o,"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":" CA\\"}"}}

        event: content_block_stop
        data: {"type":"content_block_stop","index":1}

        event: message_delta
        data: {"type":"message_delta","delta":{"stop_reason":"tool_use","stop_sequence":null},"usage":{"output_tokens":89}}

        event: message_stop
        data: {"type":"message_stop"}


        """

    /// A forced tool call to `name` with `input`, in pieces, as Claude streams it.
    static func anthropicTool(_ name: String, _ input: String) -> String {
        var out = """
            event: message_start
            data: {"type":"message_start","message":{"id":"msg_1","type":"message","role":"assistant","content":[],"model":"m","stop_reason":null,"usage":{"input_tokens":300,"output_tokens":1}}}

            event: content_block_start
            data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_1","name":"\(name)","input":{}}}


            """
        var rest = Substring(input)
        while !rest.isEmpty {
            let piece = rest.prefix(11)
            rest = rest.dropFirst(11)
            out += "event: content_block_delta\n"
            out += #"data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"#
            out += json(String(piece)) + "}}\n\n"
        }
        out += """
            event: content_block_stop
            data: {"type":"content_block_stop","index":0}

            event: message_delta
            data: {"type":"message_delta","delta":{"stop_reason":"tool_use","stop_sequence":null},"usage":{"output_tokens":120}}

            event: message_stop
            data: {"type":"message_stop"}


            """
        return out
    }

    static let anthropicMidStreamOverloaded = """
        event: message_start
        data: {"type":"message_start","message":{"id":"msg_2","type":"message","role":"assistant","content":[],"model":"m","stop_reason":null,"usage":{"input_tokens":10,"output_tokens":1}}}

        event: content_block_start
        data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Partly"}}

        event: error
        data: {"type": "error", "error": {"type": "overloaded_error", "message": "Overloaded"}}


        """

    static let anthropicMidStreamRateLimit = """
        event: message_start
        data: {"type":"message_start","message":{"id":"msg_3","type":"message","role":"assistant","content":[],"model":"m","stop_reason":null,"usage":{"input_tokens":10,"output_tokens":1}}}

        event: error
        data: {"type":"error","error":{"type":"rate_limit_error","message":"Number of request tokens has exceeded your per-minute rate limit"}}


        """

    static let anthropicCutOff = """
        event: message_start
        data: {"type":"message_start","message":{"id":"msg_4","type":"message","role":"assistant","content":[],"model":"m","stop_reason":null,"usage":{"input_tokens":10,"output_tokens":1}}}

        event: content_block_start
        data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Half"}}


        """

    static func anthropicError(_ type: String, _ message: String) -> String {
        #"{"type":"error","error":{"type":""# + type + #"","message":"# + json(message) + #"},"request_id":"req_1"}"#
    }

    /// `s` as a JSON string literal.
    static func json(_ s: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [s], options: [.withoutEscapingSlashes])
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }
}

extension ProviderPolicy {
    /// A test's settings: the provider on, consent given for `host` under today's consent
    /// text, and masking as `masking` (every kind on unless the test says otherwise, as the
    /// factory's old default had it, so the tests written before R3 mask as they did).
    static func consented(to host: String?, masking: Masker.Options = Masker.Options()) -> ProviderPolicy {
        let consent = host.map { ProviderConsent(version: ProviderConsent.textVersion, host: $0) }
        return ProviderPolicy(
            isOn: { true }, consent: { consent }, masking: { masking }, cloudListing: CloudListing(.unmarked))
    }

    /// The same, for the host `config`'s address names.
    static func consented(to config: ProviderConfig, masking: Masker.Options = Masker.Options()) -> ProviderPolicy {
        consented(to: config.host, masking: masking)
    }
}
