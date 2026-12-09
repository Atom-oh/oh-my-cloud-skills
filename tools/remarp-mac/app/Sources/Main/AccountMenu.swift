import AppKit

/// Which account menu items are usable in each sign-in state.
enum AccountMenu {
    static func isEnabled(_ action: Selector, state: AccountSession.State, hasStoredSession: Bool = false) -> Bool {
        switch (action, state) {
        case (#selector(DeckActions.signIn(_:)), .signedOut): return true
        case (#selector(DeckActions.signOut(_:)), .signedIn): return true
        // A stored token that could not be refreshed must still be clearable.
        case (#selector(DeckActions.signOut(_:)), .signedOut): return hasStoredSession
        default: return false
        }
    }

    /// "<name>로 로그인됨", with 으로 after a Hangul final consonant other than ㄹ.
    static func signedInTitle(name: String, email: String) -> String {
        let who = name.isEmpty ? email : name
        guard let last = who.unicodeScalars.last else { return "로그인됨" }
        let isHangul = (0xAC00...0xD7A3).contains(last.value)
        let final = (last.value &- 0xAC00) % 28
        let particle = isHangul && final != 0 && final != 8 ? "으로" : "로"
        return "\(who)\(particle) 로그인됨"
    }

    /// The signed-in name, or nil when signed out or signing in.
    static func signedInName(_ state: AccountSession.State) -> String? {
        if case .signedIn(let claims) = state { return claims.name }
        return nil
    }

    /// Korean text for the sign-in failure alert; never echoes server text or system English.
    static func failureMessage(_ error: Error) -> String {
        if let known = error as? LocalizedError, error is AuthError || error is AccountError,
           let text = known.errorDescription { return text }
        if error is URLError { return "네트워크에 연결할 수 없습니다" }
        return "알 수 없는 오류가 발생했습니다"
    }
}
