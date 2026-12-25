import Foundation

/// Masks secrets in text before it goes to a remote model. A defence in depth, not a
/// guarantee: it knows common formats only, and it prefers masking too much to masking too little.
public enum SecretFilter {
    public static let mask = "[segredo removido]"

    /// The text with every secret found replaced by `mask`. Text without secrets comes back unchanged,
    /// and masking twice gives the same text as masking once.
    public static func redact(_ text: String) -> String {
        // Formats replaced whole.
        let whole: [Regex<Substring>] = [
            // PEM private keys, also when the excerpt stops before the END line.
            #/-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z0-9 ]*PRIVATE KEY-----|\z)/#,
            // AWS access key ids.
            #/\b(?:AKIA|ASIA)[0-9A-Z]{16}\b/#,
            // GitHub tokens, classic and fine-grained.
            #/\bgh[pousr]_[A-Za-z0-9]{30,}/#,
            #/\bgithub_pat_[A-Za-z0-9_]{20,}/#,
            // "sk-" keys of model providers; Stripe secret and restricted keys.
            #/\bsk-[A-Za-z0-9_\-]{20,}/#,
            #/\b[sr]k_(?:live|test)_[A-Za-z0-9]{16,}/#,
            // Slack tokens.
            #/\bxox[abposr]-[A-Za-z0-9\-]{10,}/#,
            // Google API keys.
            #/\bAIza[0-9A-Za-z_\-]{35}/#,
            // JSON Web Tokens.
            #/\beyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}/#,
        ]
        // "Bearer x" and "Basic x": the scheme stays, the credential goes.
        let authorization = #/(?i)\b(bearer|basic)\s+(?!\[segredo)[A-Za-z0-9\-._~+\/]{12,}=*/#
        // "senha: x", "api_key = 'x'", "token=x": the label stays, the value goes.
        let assignment =
            #/
            (?i)\b( (?:[A-Za-z0-9]+[_\-])*
                (?: api[_\-\ ]?key | access[_\-\ ]?key | secret[_\-\ ]?key | client[_\-\ ]?secret
                  | private[_\-\ ]?key | auth[_\-\ ]?token | access[_\-\ ]?token | secret | token
                  | password | passwd | pwd | senha | segredo | chave\ de\ api )
                ["']? \s* [:=] \s*
            )
            (?!\[segredo) ( "[^"\n]*" | '[^'\n]*' | [^\s,;]+ )
            /#
        // A password inside an address, "scheme://user:password@host".
        let credentials = #/(?i)\b([a-z][a-z0-9+.\-]*:\/\/[^\s:\/@]+:)(?!\[segredo)[^\s@\/]+@/#

        var result = text
        for pattern in whole { result = result.replacing(pattern, with: mask) }
        result = result.replacing(authorization) { "\($0.output.1) \(mask)" }
        result = result.replacing(assignment) { "\($0.output.1)\(mask)" }
        result = result.replacing(credentials) { "\($0.output.1)\(mask)@" }
        return result
    }

    /// The redacted text and how many secrets were replaced, so a screen can say something was taken out.
    public static func redactCounting(_ text: String) -> (text: String, count: Int) {
        let result = redact(text)
        return (result, result.components(separatedBy: mask).count - text.components(separatedBy: mask).count)
    }

    /// A request as it may leave the machine: instructions, messages and tool results redacted. What
    /// the provider asked to see again unchanged (signed reasoning) and the model's own tool calls stay as they are.
    public static func redact(_ request: ModelRequest) -> ModelRequest {
        var request = request
        request.system = redact(request.system)
        for index in request.messages.indices {
            request.messages[index].text = redact(request.messages[index].text)
        }
        return request
    }
}
