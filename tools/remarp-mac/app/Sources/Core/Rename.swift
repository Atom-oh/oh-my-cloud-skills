import Foundation

/// A working copy's own name (core `Library::rename`). The core checks the same rules again.
enum WorkingCopyName {
    /// As core/src/library.rs `NAME_LIMIT`.
    static let limit = 120

    /// Trimmed and composed (NFC), as typed text from different input methods compares equal.
    static func normalized(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
    }

    /// Why `raw` cannot be a working-copy name, or nil when it can.
    static func problem(_ raw: String) -> String? {
        RenameRules.problem(normalized(raw), noun: "작업본 이름", limit: limit)
    }

    /// What the rename dialog says about a working copy: only its name changes; the original file
    /// (named here) keeps its name and place, and its edits and publishing history stay.
    static func explanation(sourceTitle: String, origin: String) -> String {
        var lines = ["이 Mac의 작업본 이름만 바뀝니다. 최근 항목, 창 제목, 새로 게시할 때의 제목에 이 이름을 씁니다."]
        if !origin.isEmpty {
            let file = (origin as NSString).lastPathComponent
            var folder = (origin as NSString).deletingLastPathComponent
            let home = NSHomeDirectory()
            if !home.isEmpty, folder == home || folder.hasPrefix(home + "/") { folder = "~" + folder.dropFirst(home.count) }
            lines.append("원본 파일 ‘\(file)’의 이름과 위치(\(folder))는 바뀌지 않습니다.")
        } else if !sourceTitle.isEmpty {
            lines.append("가져올 때의 제목 ‘\(sourceTitle)’은 원본 정보로 그대로 남습니다.")
        }
        lines.append("저장한 편집과 게시 기록은 그대로 유지됩니다. 이미 게시한 자료의 웹 제목은 홈의 내 서버 발표자료에서 따로 바꿉니다.")
        return lines.joined(separator: "\n")
    }
}

/// The title of a published deck as the platform lists it (PATCH /api/v1/decks/{slug} {title}).
enum ServerDeckTitle {
    /// The app's own limit, so a title stays readable in the lists. The platform's PATCH (its
    /// api/src/decks.ts PATCH_FIELDS.title, outside this repository) accepts any title that is a
    /// non-empty string after trimming and sets no length of its own; a shorter platform limit
    /// would come back as 400, which the app explains.
    static let limit = 200

    static func normalized(_ raw: String) -> String { WorkingCopyName.normalized(raw) }

    static func problem(_ raw: String) -> String? {
        RenameRules.problem(normalized(raw), noun: "제목", limit: limit)
    }

    /// What the rename dialog says about a published deck: only the title the platform lists
    /// changes; the address, audience, folder, version and the published slides stay.
    static func explanation(path: String, audience: String, revision: Int) -> String {
        "플랫폼 목록(내 발표자료와 공개 목록)에 보이는 제목만 바뀝니다. 게시한 슬라이드 내용은 바뀌지 않습니다.\n" +
            "주소(/\(path)), 공개 범위(\(audience)), 폴더 분류, 버전(v\(revision))은 그대로입니다.\n" +
            "이 Mac의 작업본 이름과 원본 파일도 바뀌지 않습니다."
    }
}

/// What the deletion confirmation of a published deck says (DELETE /api/v1/decks/{slug}).
enum ServerDeckDeletion {
    static func title(_ deckTitle: String) -> String { "‘\(deckTitle)’ 게시본을 삭제할까요?" }

    /// The deck named by its title, full address, audience and version; that it cannot be undone
    /// and its address cannot be published again; and that nothing on this Mac is removed.
    static func explanation(title: String, address: String, audience: String, revision: Int) -> String {
        "제목: \(title)\n주소: \(address)\n공개 범위: \(audience)\n게시 버전: v\(revision)\n\n" +
            "서버에서 이 게시본을 삭제합니다. 모든 버전이 함께 내려가고, 이 주소로 보던 사람은 더 이상 볼 수 없습니다. 삭제는 되돌릴 수 없습니다.\n" +
            "같은 주소는 다시 쓸 수 없습니다. 다시 게시하려면 새 주소를 정해야 합니다.\n" +
            "이 Mac의 원본 파일과 작업본은 지우지 않고 그대로 둡니다."
    }
}

enum RenameRules {
    /// Empty, a line break or control character, or longer than `limit` characters. Characters
    /// are counted as Unicode scalars and controls are category Cc, as the core counts them, so a
    /// joiner inside an emoji is allowed and both sides agree on the limit.
    static func problem(_ name: String, noun: String, limit: Int) -> String? {
        if name.isEmpty { return "\(noun)을 입력하세요." }
        if name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || CharacterSet.newlines.contains($0) }) {
            return "\(noun)에는 줄바꿈이나 제어 문자를 넣을 수 없습니다."
        }
        if name.unicodeScalars.count > limit { return "\(noun)은 \(limit)자 이내로 입력하세요." }
        return nil
    }
}
