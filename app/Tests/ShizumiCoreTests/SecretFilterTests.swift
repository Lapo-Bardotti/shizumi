import Testing

@testable import ShizumiCore

/// Every value below is made up in the shape of a real secret; none of them works anywhere.
@Suite("Secret filter before a remote model")
struct SecretFilterTests {
    let mask = SecretFilter.mask

    @Test("keys and tokens in common formats are masked whole")
    func tokens() {
        let secrets = [
            "AKIAABCDEFGHIJKLMNOP",
            "ghp_" + String(repeating: "a1B2", count: 9),
            "github_pat_" + String(repeating: "Ab1_", count: 8),
            "sk-" + String(repeating: "x9Y8", count: 8),
            "sk-ant-api03-" + String(repeating: "Zz09", count: 8),
            "sk_live_" + String(repeating: "Q1w2", count: 6),
            "xoxb-1234567890-abcdefghij",
            "AIza" + String(repeating: "B", count: 35),
            "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJhbmEifQ.c2lnbmF0dXJlLWZhbHNh",
        ]
        for secret in secrets {
            #expect(
                SecretFilter.redact("Chave do projeto \(secret) no arquivo.") == "Chave do projeto \(mask) no arquivo.")
        }
    }

    @Test("a private key block goes whole, also when the excerpt is cut before its end")
    func privateKeys() {
        let block = "-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEA\nfalsa\n-----END RSA PRIVATE KEY-----"
        #expect(SecretFilter.redact("Antes\n\(block)\nDepois") == "Antes\n\(mask)\nDepois")
        #expect(SecretFilter.redact("Antes\n-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1r…") == "Antes\n\(mask)")
    }

    @Test("passwords and tokens after a label keep the label and lose the value")
    func labelled() {
        #expect(SecretFilter.redact("senha: Banana#2026") == "senha: \(mask)")
        #expect(SecretFilter.redact("Senha = \"minha senha\"") == "Senha = \(mask)")
        #expect(SecretFilter.redact("DB_PASSWORD=hunter2; usuario=ana") == "DB_PASSWORD=\(mask); usuario=ana")
        #expect(SecretFilter.redact("api_key: 'abc123def'") == "api_key: \(mask)")
        #expect(SecretFilter.redact("\"client_secret\": \"s3cr3t\"") == "\"client_secret\": \(mask)")
        #expect(SecretFilter.redact("Authorization: Bearer abcdef0123456789xyz") == "Authorization: Bearer \(mask)")
        #expect(
            SecretFilter.redact("postgres://ana:SenhaForte1@db.example.com/app")
                == "postgres://ana:\(mask)@db.example.com/app")
    }

    @Test("ordinary text, including words like senha and token without a value, is left alone")
    func ordinaryText() {
        for text in [
            "A senha do wi-fi fica com a recepção.",
            "O token expira em uma hora, segundo a documentação.",
            "Commit 3f2c9a1 corrigiu o formulário de https://example.com/contato.",
            "Reunião às 14:30, sala 2.",
        ] {
            #expect(SecretFilter.redact(text) == text)
        }
    }

    @Test("masking twice changes nothing more")
    func idempotent() {
        let once = SecretFilter.redact("senha: abc123 e token=xyz e Bearer abcdefghijklmnop e AKIAABCDEFGHIJKLMNOP")
        #expect(once == "senha: \(mask) e token=\(mask) e Bearer \(mask) e \(mask)")
        #expect(SecretFilter.redact(once) == once)
    }
}
