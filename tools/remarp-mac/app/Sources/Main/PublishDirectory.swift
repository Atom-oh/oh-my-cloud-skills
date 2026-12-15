import Foundation

struct PublishDirectory: Decodable {
    struct Deck: Decodable, Equatable {
        let slug: String
        let customer: String?
        let title: String
        let headRev: Int
        let editable: Bool?
        let takenDown: Bool?

        var available: Bool { editable == true && takenDown != true }
    }

    let canPublish: Bool
    let decks: [Deck]
    var customers: [String] = []
    var customerFailure: String?
    var isAdmin = false

    enum CodingKeys: CodingKey { case canPublish, decks }
}

enum PublishFolder: Equatable {
    case all
    case everyone
    case customer(String)

    var name: String {
        switch self {
        case .all: return "모든 폴더"
        case .everyone: return "전체 공개 (누구나 열람)"
        case .customer(let name): return name
        }
    }

    init(_ customer: String?) {
        self = customer.map(Self.customer) ?? .everyone
    }
}

struct PublishChoice {
    let target: PublishTarget
    let existing: PublishDirectory.Deck?
    var revision: Int? { existing?.headRev }
}

struct PublishSelection {
    var folder = PublishFolder.all
    var query = ""
    var slug = ""
    var update: PublishDirectory.Deck?
    var directory: PublishDirectory?
    var selectionNotice: String?

    var customers: [String] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return directory?.customers.filter { term.isEmpty || $0.localizedCaseInsensitiveContains(term) } ?? []
    }

    var decks: [PublishDirectory.Deck] {
        directory?.decks.filter { PublishFolder($0.customer) == folder } ?? []
    }

    var canChooseDeck: Bool {
        guard let directory, directory.canPublish else { return false }
        switch folder {
        case .all: return false
        case .everyone: return true
        case .customer(let name): return directory.customerFailure == nil && directory.customers.contains(name)
        }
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
            folder = PublishFolder(restore.customer)
            update = listing.decks.first { $0.slug == restore.slug && $0.customer == restore.customer && $0.available }
        }
        if case .customer(let name) = folder, listing.customerFailure == nil, !listing.customers.contains(name) {
            clearUnavailableTarget("이전 고객 폴더를 찾을 수 없습니다.")
            return
        }
        if let slug = restore?.slug ?? update?.slug {
            let latest = listing.decks.first { $0.slug == slug }
            if latest == nil {
                clearUnavailableTarget("이전 덱을 찾을 수 없습니다.")
            } else if PublishFolder(latest?.customer) != folder {
                clearUnavailableTarget("이전 덱의 공개 범위가 다릅니다.")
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

    func choice() throws -> PublishChoice {
        guard let directory, directory.canPublish else { throw CoreError.failed("게시 권한이 없습니다.") }
        let customer: String?
        switch folder {
        case .all: throw CoreError.failed("게시할 폴더를 선택하세요.")
        case .everyone: customer = nil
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
            return try PublishChoice(target: PublishTarget(slug: update.slug, customer: customer), existing: update)
        }
        let target = try PublishTarget(slug: slug, customer: customer)
        if decks.contains(where: { $0.slug == slug && $0.available }) {
            throw CoreError.failed("이 폴더의 기존 덱을 선택하거나 다른 경로를 입력하세요.")
        }
        if directory.decks.contains(where: { $0.slug == slug && PublishFolder($0.customer) != folder }) {
            throw CoreError.failed("다른 폴더에서 사용 중인 경로입니다. 새 경로를 입력하거나 모든 폴더에서 원래 폴더의 편집 가능한 덱을 선택하세요.")
        }
        guard !directory.customers.contains(slug), !decks.contains(where: { $0.slug == slug }) else {
            throw CoreError.failed("이미 사용 중인 경로입니다. 다른 경로를 입력하세요.")
        }
        return PublishChoice(target: target, existing: nil)
    }
}
