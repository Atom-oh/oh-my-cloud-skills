/// How the app reaches a deck from JavaScript: the Remarp runtime `deck`, or the adapter
/// (app/compat.js) for an HTML deck Remarp did not build. Every call goes through `api`.
enum DeckJS {
    static let api = "__remarpApi()"
    /// The page is a deck the app can drive (Remarp's runtime, or slides the adapter found).
    static let ready = "(typeof __remarpApi === 'function' && __remarpApi() !== null)"
}
