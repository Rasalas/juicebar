import AppKit
import JuicebarCore

/// Runs the provider CLI's own sign-in in Terminal. Juicebars never sees the credentials.
@MainActor enum CLISignIn {
    static let timeout: Duration = .seconds(900)

    static func isSupported(_ account: AccountConfiguration) -> Bool { CLISetupHelp.loginCommand(for: account) != nil }

    /// The script deletes itself when the sign-in ends, which is also how the app notices.
    static func makeScript(for account: AccountConfiguration, in directory: URL = FileManager.default.temporaryDirectory) throws -> URL {
        var account = account
        let isCodex = account.provider == .codex
        // Resolve like the quota reader, so both use the same installation without a shell PATH.
        account.executablePath = try ProcessClient.executable(isCodex ? "codex" : "claude", custom: account.executablePath).path
        guard let command = CLISetupHelp.loginCommand(for: account) else { throw ProviderFailure.missingExecutable(account.provider.name) }
        let url = directory.appendingPathComponent("juicebars-login-\(UUID().uuidString).command")
        let word = CLISetupHelp.shellWord
        let hint = account.expectedLogin.map { tr("{0}: Bitte im Browser mit {1} anmelden.", account.displayName, $0) }
            ?? tr("{0}: Im Browser zählt das Konto, das dort gerade aktiv ist.", account.displayName)
        let script = """
        #!/bin/zsh -f
        script=\(word(url.path))
        trap '/bin/rm -f -- "$script"' EXIT
        trap 'exit 1' HUP INT TERM
        unset CLAUDE_CONFIG_DIR CODEX_HOME
        print -r -- \(word(hint))
        if \(command); then print -r -- \(word(tr("Fertig. Juicebars aktualisiert das Konto. Dieses Fenster kann geschlossen werden.")))
        else print -r -- \(word(tr("Die Anmeldung wurde nicht abgeschlossen.")))
        fi

        """
        guard FileManager.default.createFile(atPath: url.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700]) else {
            throw ProviderFailure.unavailable(tr("Das Terminal konnte nicht geöffnet werden."))
        }
        return url
    }
}
