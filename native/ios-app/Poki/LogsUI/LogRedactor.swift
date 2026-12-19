import Foundation

/// Masks secrets that can reach a log line: Authorization and Cookie headers, bearer and basic
/// credentials, JSON web tokens, known API key prefixes, URL user info, and values of fields named
/// like secrets (api key, token, password, client secret, …). Idempotent: masking a masked line
/// leaves it unchanged.
enum LogRedactor {
    static let mark = "[REDACTED]"

    private struct Rule {
        let expression: NSRegularExpression
        let template: String
    }

    private static let rules: [Rule] = {
        func rule(_ pattern: String, _ template: String = mark) -> Rule {
            // Fixed patterns; a failed compile is a programming error covered by PokimuseLogsTests.
            Rule(expression: try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive]), template: template)
        }
        return [
            // Authorization / Proxy-Authorization with a scheme: keep "Bearer"/"Basic", mask the credential.
            rule(#"(?<![A-Za-z0-9_\-])((?:proxy-)?authorization"?\s*[:=]\s*(?:bearer|basic|token|digest)\s+)("[^"]*"|'[^']*'|[^\s,;]+)"#,
                 "$1" + mark),
            // Authorization without a recognised scheme (JSON, quoted, or a bare value).
            rule(#"(?<![A-Za-z0-9_\-])((?:proxy-)?authorization"?\s*[:=]\s*)(?!(?:bearer|basic|token|digest)\s+)("[^"]*"|'[^']*'|[^\s,;]+)"#,
                 "$1" + mark),
            // Cookie / Set-Cookie: the rest of the header value stays out of the log.
            rule(#"(?<![A-Za-z0-9_\-])((?:set-)?cookie"?\s*[:=]\s*)("[^"]*"|'[^']*'|[^\r\n]+)"#,
                 "$1" + mark),
            // Bearer / Basic credentials anywhere: token-like values (8+ chars with a digit or symbol).
            rule(#"\b(bearer|basic)\s+(?=[A-Za-z0-9._~+/=\-]{8,})(?=[A-Za-z0-9._~+/=\-]*[0-9._~+/=\-])[A-Za-z0-9._~+/=\-]+"#,
                 "$1 " + mark),
            // JSON web tokens.
            rule(#"\beyJ[A-Za-z0-9_\-]{4,}\.[A-Za-z0-9_\-]{4,}\.[A-Za-z0-9_\-]*"#, mark),
            // Known API key and token prefixes.
            rule(#"\b(?:sk|pk|rk)-(?:live_|test_|proj-|ant-)?[A-Za-z0-9_\-]{16,}"#, mark),
            rule(#"\bsk_(?:live|test)_[A-Za-z0-9]{10,}"#, mark),
            rule(#"\b(?:hf|or|gsk)_[A-Za-z0-9_\-]{16,}"#, mark),
            rule(#"\bxox[abprs]-[A-Za-z0-9\-]{10,}"#, mark),
            rule(#"\bAIza[0-9A-Za-z_\-]{20,}"#, mark),
            rule(#"\bgh[pousr]_[A-Za-z0-9]{20,}"#, mark),
            rule(#"\bgithub_pat_[A-Za-z0-9_]{20,}"#, mark),
            rule(#"\bAKIA[0-9A-Z]{16}\b"#, mark),
            // Credentials embedded in a URL: scheme://user:password@host.
            rule(#"\b([a-z][a-z0-9+.\-]*://)([^/\s:@]+):([^/\s@]+)@"#, "$1$2:" + mark + "@"),
            // A bare "key" field at a word start (apiKey, access key, private_key, … are covered below).
            rule(#"(?<![A-Za-z0-9_\-])("?key"?\s*[:=]\s*)("[^"]*"|'[^']*'|[^\s,;&}]+)"#, "$1" + mark),
            // Values of fields named like secrets, in JSON, key=value and key: value forms.
            rule(#"(?<![A-Za-z0-9_\-])("?[A-Za-z0-9_\-]*?(?:api[\s_\-]?key|access[\s_\-]?key|secret|token|password|passwd|pwd|credential|private[\s_\-]?key|client[\s_\-]?secret|session[\s_\-]?id|auth[\s_\-]?key)[A-Za-z0-9_\-]*"?(?![A-Za-z0-9_\-])\s*[:=]\s*)("[^"]*"|'[^']*'|[^\s,;&}]+)"#,
                 "$1" + mark),
        ]
    }()

    static func redact(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var output = text
        for rule in rules {
            let range = NSRange(output.startIndex..., in: output)
            output = rule.expression.stringByReplacingMatches(in: output, range: range, withTemplate: rule.template)
        }
        return output
    }

    /// Second pass applied to everything the log center exports: the ingest rules again, plus
    /// long random strings and email addresses that ordinary log lines may carry.
    static func redactForExport(_ text: String) -> String {
        var output = redact(text)
        for rule in exportRules {
            let range = NSRange(output.startIndex..., in: output)
            output = rule.expression.stringByReplacingMatches(in: output, range: range, withTemplate: rule.template)
        }
        return output
    }

    private static let exportRules: [Rule] = {
        func rule(_ pattern: String, _ template: String = mark) -> Rule {
            Rule(expression: try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive]), template: template)
        }
        return [
            // 32 or more key-like characters mixing letters and digits: opaque keys, session ids, UUIDs.
            rule(#"\b(?=[A-Za-z0-9+/_\-]*[0-9])(?=[A-Za-z0-9+/_\-]*[A-Za-z])[A-Za-z0-9+/_\-]{32,}={0,2}"#),
            rule(#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#),
        ]
    }()
}
