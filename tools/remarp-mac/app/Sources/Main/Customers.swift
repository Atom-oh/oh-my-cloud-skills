import Foundation

struct CustomerList: Decodable {
    var customers: [Customer]
    let canViewPasswords: Bool?

    // The pre-generation API returns neither field, even for an empty list.
    var supportsPasswords: Bool {
        canViewPasswords != nil || customers.contains { $0.password != nil }
    }
}

struct Customer: Decodable, Identifiable {
    let name: String
    let decks: Int?
    var password: String?
    var id: String { name }

    static func valid(_ name: String) -> Bool {
        name.range(of: #"\A[a-z0-9][a-z0-9-]{1,62}\z"#, options: .regularExpression) != nil
    }

    static func issue(_ name: String, in customers: [Customer]) -> String? {
        if !valid(name) {
            let suggestion = name.lowercased()
            if valid(suggestion) { return "소문자로 입력하세요. 추천 경로 /" + suggestion }
            return "영문 소문자 또는 숫자로 시작하는 2~63자의 영문 소문자, 숫자, 하이픈을 입력하세요."
        }
        guard (try? PublishTarget(slug: name, customer: nil)) != nil else {
            return "예약된 경로입니다. 다른 경로를 입력하세요."
        }
        return customers.contains { $0.name == name } ? "이미 등록된 고객입니다. 목록에서 재설정하세요." : nil
    }
}

enum CustomerPasswordChoice {
    case manual(String)
    case generate

    static func issue(_ input: String) -> String? {
        if input.unicodeScalars.count > 128 { return message(for: "password_too_long") }
        if input.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count < 8 {
            return message(for: "weak_password")
        }
        return nil
    }

    static func message(for code: String?) -> String? {
        switch code {
        case "weak_password": return "앞뒤 공백을 제외하고 비밀번호를 8자 이상 입력하세요."
        case "password_too_long": return "공백을 포함해 비밀번호를 128자 이하로 입력하세요."
        default: return nil
        }
    }
}

struct CustomerPassword {
    let name: String
    let value: String?
    let updated: String?
    let storageFailed: Bool
    var warnings: [String] = []

    var warningText: String? {
        let messages = warnings.compactMap { code -> String? in
            switch code {
            case "logo_not_cleared": return "이전 로고를 지우지 못했습니다. 웹 대시보드에서 로고 삭제를 다시 눌러 주세요."
            case "catalog_not_published": return "고객 목록 게시가 지연됩니다. 다음 고객 변경이나 자료 게시 때 다시 게시됩니다."
            default: return nil
            }
        }
        return messages.isEmpty ? nil : messages.joined(separator: "\n")
    }
}

/// A generated password can be the only accessible copy. Never replace it on a list refresh.
struct CustomerPasswordPanel {
    private(set) var result: CustomerPassword?
    private(set) var requiresConfirmation = false
    var visible = false
    var copied = false

    mutating func show(_ reply: CustomerPassword, generated: Bool, denied: Bool) {
        guard !requiresConfirmation, reply.value != nil, generated || !denied else { return }
        result = reply
        requiresConfirmation = generated && (reply.storageFailed || denied)
        visible = !generated
        copied = false
    }

    mutating func denyViewing() {
        if let result, result.updated == nil {
            requiresConfirmation = true
        } else {
            self = CustomerPasswordPanel()
        }
    }

    mutating func dismissIfRecoverable() {
        if !requiresConfirmation { self = CustomerPasswordPanel() }
    }
}

extension Publisher {
    func customerList() async throws -> CustomerList {
        let data = try await apiData("customers")
        var listing = try JSONDecoder().decode(CustomerList.self, from: data)
        var seen = Set<String>()
        listing.customers = listing.customers.filter { row in
            Customer.valid(row.name) && (row.decks ?? 0) >= 0 && seen.insert(row.name).inserted
        }.sorted { $0.name < $1.name }
        return listing
    }

    func customerPassword(_ name: String) async throws -> CustomerPassword {
        guard Customer.valid(name) else { throw AuthError.malformed }
        let data = try await apiData("customers/\(name)/password")
        let reply = try JSONDecoder().decode(PasswordReply.self, from: data)
        guard reply.customer == name else { throw AuthError.malformed }
        switch reply.status {
        case "available":
            guard let value = reply.password, !value.isEmpty, let updated = reply.updatedAt else {
                throw AuthError.malformed
            }
            return CustomerPassword(name: name, value: value, updated: updated, storageFailed: false)
        case "reset_required":
            return CustomerPassword(name: name, value: nil, updated: nil, storageFailed: false)
        default: throw AuthError.malformed
        }
    }

    func setPassword(_ name: String, create: Bool, choice: CustomerPasswordChoice) async throws -> CustomerPassword {
        guard customerAdmin else { throw AccountError.server(403) }
        guard Customer.valid(name) else { throw AuthError.malformed }
        var body: [String: Any]
        switch choice {
        case .manual(let input):
            guard CustomerPasswordChoice.issue(input) == nil else { throw AuthError.malformed }
            body = ["password": input]
        case .generate:
            body = ["generate": true]
        }
        if create { body["create"] = true }
        let data = try await apiData("admin/customers/" + name, body, method: "PUT", customerWrite: true)
        let reply = try JSONDecoder().decode(PasswordReply.self, from: data)
        let failed = reply.code == "password_not_stored"
        guard reply.customer == name else { throw AuthError.malformed }
        let value: String?
        switch choice {
        case .manual:
            guard failed || reply.created != nil else { throw AuthError.malformed }
            value = failed ? reply.password : nil
        case .generate:
            guard failed || (reply.generated == true && reply.password?.isEmpty == false)
            else { throw AuthError.malformed }
            value = reply.password
        }
        return CustomerPassword(name: name, value: value, updated: nil, storageFailed: failed,
                                warnings: reply.warnings ?? [])
    }
}

private struct PasswordReply: Decodable {
    let customer: String
    let status: String?
    let password: String?
    let updatedAt: String?
    let created: Bool?
    let generated: Bool?
    let code: String?
    let warnings: [String]?
}
