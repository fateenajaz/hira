import Foundation
import llama

/// The bundled runtime reads Hira's GGUF directly. Each request owns its context
/// and releases GPU allocations before another model can be selected or removed.
enum LocalInference {
    private static let initialize: Void = llama_backend_init()

    nonisolated static func generate(file: URL, instructions: String, message: String, json: Bool) throws -> String {
        _ = initialize
        try Task.checkCancellation()
        guard let model = llama_model_load_from_file(file.path, llama_model_default_params()) else {
            throw ProviderError("Couldn’t load this model. Try a smaller model or download it again.")
        }
        defer { llama_model_free(model) }
        guard let vocab = llama_model_get_vocab(model) else { throw ProviderError("Missing model vocabulary.") }
        // ChatML is the instruction format of the Qwen2.5 Instruct models in the catalog.
        func escaped(_ value: String) -> String { value.replacingOccurrences(of: "<|", with: "< |") }
        let prompt = "<|im_start|>system\n" + escaped(instructions) + "<|im_end|>\n<|im_start|>user\n" +
            escaped(message) + "<|im_end|>\n<|im_start|>assistant\n"
        let byteCount = Int32(prompt.utf8.count)
        let count = -llama_tokenize(vocab, prompt, byteCount, nil, 0, false, true)
        guard count > 0, count <= 15872 else { throw ProviderError("This request is too long for the local context. Shorten the input and try again.") }
        var tokens = [llama_token](repeating: 0, count: Int(count))
        guard llama_tokenize(vocab, prompt, byteCount, &tokens, count, false, true) == count else { throw ProviderError("Couldn’t tokenize this request.") }
        var params = llama_context_default_params()
        params.n_ctx = UInt32(count) + 512
        params.n_batch = 512
        guard let context = llama_init_from_model(model, params) else { throw ProviderError("Insufficient memory for this model and request.") }
        defer { llama_free(context) }
        guard let sampler = llama_sampler_chain_init(llama_sampler_chain_default_params()) else { throw ProviderError("Couldn’t initialize model sampling.") }
        defer { llama_sampler_free(sampler) }
        if json {
            let grammar = #"""
            root ::= "{" ws "\"kind\"" ws ":" ws kind ws "," ws "\"reply\"" ws ":" ws str (ws "," ws str ws ":" ws str)* ws "}"
            kind ::= "\"conversation\"" | "\"action\"" | "\"clarify\"" | "\"task\""
            str ::= "\"" ([^"\\\x00-\x1F] | "\\" (["\\/bfnrt] | "u" [0-9a-fA-F] [0-9a-fA-F] [0-9a-fA-F] [0-9a-fA-F]))* "\""
            ws ::= [ \t\n\r]*
            """#
            guard let rules = llama_sampler_init_grammar(vocab, grammar, "root") else { throw ProviderError("Couldn’t initialize structured output.") }
            llama_sampler_chain_add(sampler, rules)
        }
        llama_sampler_chain_add(sampler, llama_sampler_init_greedy())

        func decode(_ batch: UnsafeMutablePointer<llama_token>, count: Int) throws {
            try Task.checkCancellation()
            guard llama_decode(context, llama_batch_get_one(batch, Int32(count))) == 0 else {
                throw ProviderError("The local model could not process this request.")
            }
        }
        try tokens.withUnsafeMutableBufferPointer { buffer in
            for offset in stride(from: 0, to: buffer.count, by: 512) {
                try decode(buffer.baseAddress!.advanced(by: offset), count: min(512, buffer.count - offset))
            }
        }
        var output = Data()
        var piece = [CChar](repeating: 0, count: 256)
        for _ in 0..<512 {
            try Task.checkCancellation()
            var token = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, token) { break }
            var n = llama_token_to_piece(vocab, token, &piece, Int32(piece.count), 0, false)
            if n < 0 {
                piece = [CChar](repeating: 0, count: Int(-n))
                n = llama_token_to_piece(vocab, token, &piece, Int32(piece.count), 0, false)
            }
            guard n >= 0 else { throw ProviderError("Invalid token returned by local model.") }
            piece.withUnsafeBytes { output.append(contentsOf: $0.prefix(Int(n))) }
            try decode(&token, count: 1)
        }
        let answer = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { throw ProviderError("The model returned an empty reply.") }
        return answer
    }
}
