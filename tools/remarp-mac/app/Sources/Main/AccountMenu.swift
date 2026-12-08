import AppKit

/// Which account menu items are usable in each sign-in state.
enum AccountMenu {
    static func isEnabled(_ action: Selector, state: AccountSession.State) -> Bool {
        switch (action, state) {
        case (#selector(DeckActions.signIn(_:)), .signedOut): return true
        case (#selector(DeckActions.signOut(_:)), .signedIn): return true
        default: return false
        }
    }

    /// The signed-in name, or nil when signed out or signing in.
    static func signedInName(_ state: AccountSession.State) -> String? {
        if case .signedIn(let claims) = state { return claims.name }
        return nil
    }
}
