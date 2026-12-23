import Foundation

struct PublishDirectory: Decodable {
    struct Deck: Codable, Equatable {
        let slug: String
        let customer: String?
        let title: String
        let headRev: Int
        var owned: Bool? = nil
        let editable: Bool?
        let takenDown: Bool?
        /// Topic folder of a public deck. Missing means unfiled on a server with folders.
        var folderId: String? = nil
        var folderRevision: Int? = nil
        /// Published but not public: only its owner, editors and admins can read it until its owner
        /// makes it public. Unrelated to the Markdown `Draft` below.
        var unreleased: Bool? = nil

        var available: Bool { editable == true && takenDown != true }
    }

    /// A topic folder only classifies public decks. It never changes a deck's address or audience.
    struct Folder: Equatable {
        let id: String
        let name: String

        /// Ids are issued by the server. The app never derives one from a name.
        static func valid(_ id: String) -> Bool {
            id.range(of: #"\A[a-z0-9][a-z0-9-]{0,59}\z"#, options: .regularExpression) != nil
        }

        static func parse(_ value: Any?) throws -> Folder {
            guard let row = value as? [String: Any], let id = row["id"] as? String, valid(id),
                  let raw = row["name"] as? String else { throw AuthError.malformed }
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 60, !name.contains(where: \.isNewline) else { throw AuthError.malformed }
            return Folder(id: id, name: name)
        }
    }

    /// Unsupported: the server answered 404. Failed: any other lookup error.
    /// Neither state lets the app state or change a deck's classification.
    enum FolderLookup: Equatable {
        case unsupported
        case failed(String)
        case loaded([Folder])
    }

    /// A list row only: the draft's body is never part of the listing (or of the account cache).
    struct Draft: Codable, Equatable {
        let slug: String
        let title: String
        let updatedAt: String
        let revision: Int
    }

    let canPublish: Bool
    let decks: [Deck]
    var drafts: [Draft]?
    /// The server can keep a deck private. One that cannot would ignore the request and publish it.
    var unreleasedDecks: Bool?
    var customers: [String] = []
    var customerFailure: String?
    var folderLookup = FolderLookup.unsupported
    var isAdmin = false

    var folders: [Folder] {
        if case .loaded(let folders) = folderLookup { return folders }
        return []
    }

    var foldersLoaded: Bool {
        if case .loaded = folderLookup { return true }
        return false
    }

    var folderFailure: String? {
        if case .failed(let reason) = folderLookup { return reason }
        return nil
    }

    func folder(_ id: String) -> Folder? { folders.first { $0.id == id } }

    enum CodingKeys: CodingKey { case canPublish, decks, drafts, unreleasedDecks }
}

/// A customer and a topic folder can share a name. They are separate cases and never compared as text.
enum PublishFolder: Hashable {
    case all
    case everyone
    case topic(String)
    case customer(String)

    var name: String {
        switch self {
        case .all: return "모든 폴더"
        case .everyone: return "전체 공개 (누구나 열람)"
        case .topic(let id): return id
        case .customer(let name): return name
        }
    }

    var isPublic: Bool {
        switch self {
        case .everyone, .topic: return true
        case .all, .customer: return false
        }
    }

    init(_ customer: String?, folder: String? = nil) {
        if let customer {
            self = .customer(customer)
        } else {
            self = folder.map(Self.topic) ?? .everyone
        }
    }

    var customerName: String? {
        if case .customer(let name) = self { return name }
        return nil
    }

    /// Customer decks ignore any folder field: a topic folder never lists them.
    init(_ deck: PublishDirectory.Deck) {
        self.init(deck.customer, folder: deck.customer == nil ? deck.folderId : nil)
    }
}

struct PublishChoice {
    let target: PublishTarget
    let existing: PublishDirectory.Deck?
    /// The folder name shown to the user, or the unfiled label when the server has folders.
    var folderLabel: String?
    /// A topic folder to create after the final confirmation, from a typed `folder/deck` path.
    var newFolder: String?
    /// The deck part as typed, when the app changed it to fit the slug rules.
    var typedDeck: String?
    /// 비공개로 게시: nobody but the owner, editors and admins can open it until the owner makes it public.
    var isPrivate = false
    var revision: Int? { existing?.headRev }

    init(target: PublishTarget, existing: PublishDirectory.Deck?, folderLabel: String? = nil,
         newFolder: String? = nil, typedDeck: String? = nil) {
        self.target = target
        self.existing = existing
        self.folderLabel = folderLabel
        self.newFolder = newFolder
        self.typedDeck = typedDeck
    }

    static let unfiled = "미분류"

    var isFiled: Bool { target.folder != nil || newFolder != nil }

    var scope: String {
        guard target.customer == nil, let folderLabel else { return target.scope }
        return target.scope + (isFiled ? " · 폴더 " + folderLabel : " · " + folderLabel)
    }

    /// Who can open it right after publishing.
    var audience: String { isPrivate ? "비공개 (공개한 뒤 \(scope))" : scope }
}

/// A public `folder/deck` path typed under 새 게시: exactly one folder level, nothing deeper.
enum PublishPath {
    /// The platform's comparison form: NFKC, trimmed, runs of spaces collapsed.
    static func displayName(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " +", with: " ", options: .regularExpression)
    }

    static func key(_ text: String) -> String { displayName(text).lowercased() }

    /// The platform's folder name rule. Names it reserves for the listing itself are refused.
    static func validName(_ name: String) -> Bool {
        name.range(of: #"\A[\p{L}\p{N}][\p{L}\p{N}\p{M} ._+-]{0,59}\z"#, options: .regularExpression) != nil
            && !["전체", "미분류"].contains(name)
    }
}

struct PublishSelection {
    var folder = PublishFolder.all
    var query = ""
    var slug = ""
    var update: PublishDirectory.Deck?
    var directory: PublishDirectory?
    var selectionNotice: String?
    /// The user's wish for a new deck. What applies is `isPrivate`.
    var keepsPrivate = false

    /// A new deck can be private when the server supports it. An existing deck keeps its state: a
    /// private one stays private, and one that is already public cannot hold a private version.
    var isPrivate: Bool {
        if let update { return update.unreleased == true }
        return keepsPrivate && canKeepPrivate
    }

    var canKeepPrivate: Bool { directory?.unreleasedDecks == true }

    var privacyNote: String {
        switch update.map({ $0.unreleased == true }) {
        case nil: return "나와 편집자, 관리자만 열 수 있습니다. 확인한 다음 홈 ▸ 내 게시본 관리에서 공개합니다."
        case true?: return "아직 비공개인 덱입니다. 새 버전도 비공개로 남습니다. 공개는 소유자가 홈 ▸ 내 게시본 관리에서 합니다."
        case false?: return "이미 공개된 덱이라 새 버전이 바로 공개됩니다. 비공개로 먼저 보려면 새 덱 경로로 게시하세요."
        }
    }

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var customers: [String] {
        let term = self.term
        return directory?.customers.filter { term.isEmpty || $0.localizedCaseInsensitiveContains(term) } ?? []
    }

    var topicFolders: [PublishDirectory.Folder] {
        let term = self.term
        return directory?.folders.filter {
            term.isEmpty || $0.name.localizedCaseInsensitiveContains(term) || $0.id.localizedCaseInsensitiveContains(term)
        } ?? []
    }

    var decks: [PublishDirectory.Deck] {
        directory?.decks.filter { PublishFolder($0) == folder } ?? []
    }

    /// The visible name of a folder. Unfiled is only named when the server reported its folders.
    func title(_ destination: PublishFolder) -> String {
        switch destination {
        case .everyone where directory?.foldersLoaded == true: return PublishChoice.unfiled
        case .topic(let id): return directory?.folder(id)?.name ?? id
        default: return destination.name
        }
    }

    var canChooseDeck: Bool {
        guard let directory, directory.canPublish else { return false }
        switch folder {
        case .all: return false
        case .everyone: return true
        case .topic(let id): return directory.folder(id) != nil
        case .customer(let name): return directory.customerFailure == nil && directory.customers.contains(name)
        }
    }

    /// Public destinations for an explicit classification change of the selected deck.
    var moveDestinations: [PublishFolder] {
        guard let directory, directory.canPublish, directory.foldersLoaded, folder.isPublic,
              let update, update.customer == nil, update.available, decks.contains(update),
              // The platform moves only a deck that has a published version.
              update.headRev > 0 else { return [] }
        return ([PublishFolder.everyone] + directory.folders.map { .topic($0.id) }).filter { $0 != folder }
    }

    mutating func navigate(_ destination: PublishFolder) {
        if destination != folder { slug = "" }
        folder = destination
        update = nil
        selectionNotice = nil
    }

    /// A native row change must never leave a different deck or a typed slug armed.
    mutating func selectRow(_ deck: PublishDirectory.Deck?) {
        guard canChooseDeck else { return }
        slug = ""
        update = nil
        selectionNotice = nil
        guard let deck else { return }
        guard deck.available, decks.contains(deck) else {
            selectionNotice = deck.takenDown == true
                ? "게시가 중단된 덱입니다. 다른 덱을 선택하세요."
                : "갱신할 수 없는 덱입니다. 편집 권한이 있는 다른 덱을 선택하세요."
            return
        }
        update = deck
    }

    mutating func refresh(_ listing: PublishDirectory, previous: PublishTarget?) {
        let restore = directory == nil ? previous : nil
        directory = listing
        selectionNotice = nil
        if let restore {
            folder = PublishFolder(restore.customer, folder: restore.folder)
            // An existing public deck keeps its address and audience wherever it is filed.
            // A saved folder is only followed when the server reported its folders.
            if restore.customer == nil, restore.folder == nil || listing.foldersLoaded,
               let deck = listing.decks.first(where: { $0.slug == restore.slug && $0.customer == nil }) {
                folder = PublishFolder(deck)
            }
            update = listing.decks.first { $0.slug == restore.slug && PublishFolder($0) == folder && $0.available }
        }
        if case .customer(let name) = folder, listing.customerFailure == nil, !listing.customers.contains(name) {
            clearUnavailableTarget("이전 고객 폴더를 찾을 수 없습니다.")
            return
        }
        if case .topic(let id) = folder {
            switch listing.folderLookup {
            case .unsupported:
                clearUnavailableTarget("이 서버에서는 주제 폴더를 사용할 수 없습니다.")
                return
            case .failed:
                clearUnavailableTarget("주제 폴더 목록을 확인하지 못했습니다.")
                return
            case .loaded(let folders) where !folders.contains(where: { $0.id == id }):
                clearUnavailableTarget("이전 주제 폴더를 찾을 수 없습니다.")
                return
            case .loaded: break
            }
        }
        if let slug = restore?.slug ?? update?.slug {
            let latest = listing.decks.first { $0.slug == slug }
            if latest == nil {
                clearUnavailableTarget("이전 덱을 찾을 수 없습니다.")
            } else if latest?.customer != folder.customerName {
                clearUnavailableTarget("이전 덱의 공개 범위가 다릅니다.")
            } else if latest.map({ PublishFolder($0) }) != folder {
                clearUnavailableTarget("이전 덱의 폴더 분류가 변경되었습니다.")
            } else if latest?.takenDown == true {
                clearUnavailableTarget("이전 덱은 게시가 중단되었습니다.")
            } else if latest?.editable != true {
                clearUnavailableTarget("이전 덱을 편집할 권한이 없습니다.")
            } else if latest?.headRev != update?.headRev {
                clearUnavailableTarget("이전 덱의 버전이 변경되었습니다.")
            } else {
                update = latest
            }
        }
    }

    private mutating func clearUnavailableTarget(_ reason: String) {
        navigate(.all)
        selectionNotice = reason + " 폴더와 덱을 다시 선택하세요."
    }

    /// reactive_presentation@94305b2d platform/lib/dashboard/deck-name.js and platform/api/src/workspace.ts.
    /// ECMAScript trim includes BOM and excludes NEXT LINE (U+0085).
    static func deckSlug(_ raw: String) throws -> String {
        var trim = CharacterSet.whitespacesAndNewlines
        trim.insert(charactersIn: "\u{FEFF}")
        trim.remove(charactersIn: "\u{0085}\u{200B}")
        let name = raw.trimmingCharacters(in: trim).precomposedStringWithCanonicalMapping
        guard !name.isEmpty, name.utf16.count <= 256, name != ".", name != "..",
              name.range(of: #"[\/\\\p{Cc}]"#, options: .regularExpression) == nil else {
            throw CoreError.failed("덱 이름을 입력하세요. /는 공개 폴더 구분에만 사용할 수 있습니다.")
        }
        let legacy = name.replacingOccurrences(of: "_", with: "-")
        if legacy.range(of: #"\A[a-z0-9][a-z0-9-]{1,62}\z"#, options: .regularExpression) != nil {
            return legacy
        }
        let ascii = name.replacingOccurrences(of: "[^A-Za-z0-9]+", with: "-", options: .regularExpression)
        let stem = String(ascii.lowercased().prefix(38)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return (stem.isEmpty ? "deck" : stem) + "-" + String(sha256Hex(name).prefix(24))
    }

    func choice() throws -> PublishChoice {
        var choice = try destination()
        choice.isPrivate = isPrivate
        return choice
    }

    private func destination() throws -> PublishChoice {
        guard let directory, directory.canPublish else { throw CoreError.failed("게시 권한이 없습니다.") }
        let customer: String?
        var topic: String?
        var label: String?
        switch folder {
        case .all: throw CoreError.failed("게시할 폴더를 선택하세요.")
        case .everyone:
            customer = nil
            label = directory.foldersLoaded ? PublishChoice.unfiled : nil
        case .topic(let id):
            if let failure = directory.folderFailure { throw CoreError.failed(failure) }
            guard let match = directory.folder(id) else {
                throw CoreError.failed("주제 폴더를 찾을 수 없습니다. 모든 폴더에서 다른 대상을 선택하세요.")
            }
            customer = nil
            topic = match.id
            label = match.name
        case .customer(let name):
            if let failure = directory.customerFailure { throw CoreError.failed(failure) }
            guard directory.customers.contains(name) else {
                throw CoreError.failed("고객 폴더를 찾을 수 없습니다. 모든 폴더에서 다른 대상을 선택하세요.")
            }
            customer = name
        }
        if let update {
            guard update.available, decks.contains(update), update.headRev >= 0 else {
                throw CoreError.failed("이 덱은 갱신할 수 없습니다.")
            }
            return PublishChoice(target: try PublishTarget(slug: update.slug, customer: customer, folder: topic),
                                 existing: update, folderLabel: label)
        }
        if self.slug.contains("/") { return try pathChoice(directory) }
        let typed = self.slug
        let slug = try Self.deckSlug(typed)
        let target = try PublishTarget(slug: slug, customer: customer, folder: topic)
        if decks.contains(where: { $0.slug == slug && $0.available }) {
            throw CoreError.failed("이 폴더의 기존 덱을 선택하거나 다른 경로를 입력하세요.")
        }
        if directory.decks.contains(where: { $0.slug == slug && PublishFolder($0) != folder }) {
            throw CoreError.failed("다른 폴더에서 사용 중인 경로입니다. 새 경로를 입력하거나 모든 폴더에서 원래 폴더의 편집 가능한 덱을 선택하세요.")
        }
        guard !directory.customers.contains(slug), !decks.contains(where: { $0.slug == slug }) else {
            throw CoreError.failed("이미 사용 중인 경로입니다. 다른 경로를 입력하세요.")
        }
        return PublishChoice(target: target, existing: nil, folderLabel: label, typedDeck: typed == slug ? nil : typed)
    }

    /// `folder/deck` under 전체 공개: reuse a folder that matches by name or id, or create one
    /// only after the final confirmation. Nothing here falls back to another folder or audience.
    private func pathChoice(_ directory: PublishDirectory) throws -> PublishChoice {
        guard folder == .everyone else {
            throw CoreError.failed("폴더/덱 경로는 모든 폴더 ▸ 전체 공개의 \(PublishChoice.unfiled)에서 새 게시할 때만 입력할 수 있습니다.")
        }
        guard directory.foldersLoaded else {
            throw CoreError.failed(directory.folderFailure ?? "이 서버에서는 주제 폴더를 쓸 수 없습니다. 덱 경로만 입력하세요.")
        }
        let parts = slug.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else {
            throw CoreError.failed("폴더와 덱을 한 단계로만 입력하세요 (예: claude-code/ch2-bedrock).")
        }
        let name = PublishPath.displayName(parts[0])
        let typed = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !typed.isEmpty else {
            throw CoreError.failed("폴더 이름과 덱 경로를 모두 입력하세요 (예: claude-code/ch2-bedrock).")
        }
        let deck = try Self.deckSlug(typed)
        let key = PublishPath.key(name)
        let matches = directory.folders.filter { PublishPath.key($0.name) == key || $0.id == key }
        guard matches.count <= 1 else {
            throw CoreError.failed("입력한 폴더가 여러 주제 폴더와 일치합니다. 모든 폴더에서 폴더를 직접 열어 게시하세요.")
        }
        let target: PublishTarget
        var created: String?
        if let match = matches.first {
            target = try PublishTarget(slug: deck, customer: nil, folder: match.id)
        } else {
            guard !directory.customers.contains(key) else {
                throw CoreError.failed("고객 폴더와 같은 이름의 주제 폴더는 만들 수 없습니다. 다른 폴더 이름을 입력하세요.")
            }
            guard PublishPath.validName(name) else {
                throw CoreError.failed("새 폴더 이름은 글자나 숫자로 시작하고 글자, 숫자, 공백, 마침표(.), 밑줄(_), 더하기(+), 하이픈(-)만 써서 60자 이내로 입력하세요. 전체와 미분류는 쓸 수 없습니다.")
            }
            target = try PublishTarget(slug: deck, customer: nil)
            created = name
        }
        // A new deck never takes over an existing one, in any folder or audience.
        guard !directory.decks.contains(where: { $0.slug == deck }), !directory.customers.contains(deck) else {
            throw CoreError.failed("이미 사용 중인 덱 경로입니다. 다른 덱 경로를 입력하세요. 기존 덱은 해당 폴더에서 선택해 갱신하세요.")
        }
        return PublishChoice(target: target, existing: nil, folderLabel: matches.first?.name ?? name,
                             newFolder: created, typedDeck: deck == typed ? nil : typed)
    }
}
