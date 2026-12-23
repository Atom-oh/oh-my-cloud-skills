import AppKit

/// The pre-publish check's result (`app/publish_check.py` through the core): a static 0-100 score
/// of the audience folder about to be uploaded. It informs the final confirmation and never
/// blocks publishing. Matched sensitive values arrive masked.
struct PublishQuality: Equatable {
    struct Finding: Equatable {
        var rule: String
        /// "critical", "warning" or "info".
        var severity: String
        var category: String
        var message: String
        /// 1-based slide numbers, at most a few.
        var slides: [Int]
    }

    var score: Int
    /// "good", "review", "fix" or "risk".
    var grade: String
    var label: String
    var critical: Int
    var warnings: Int
    var slides: Int
    /// Some categories could not be measured.
    var partial: Bool
    /// Why the score was held below the good band.
    var caps: [String]
    var findings: [Finding]

    init?(_ value: Any) {
        guard let d = value as? [String: Any], let score = d["score"] as? Int, let grade = d["grade"] as? String,
              let label = d["label"] as? String else { return nil }
        self.score = score
        self.grade = grade
        self.label = label
        critical = d["critical"] as? Int ?? 0
        warnings = d["warnings"] as? Int ?? 0
        slides = d["slides"] as? Int ?? 0
        partial = d["partial"] as? Bool == true
        caps = d["caps"] as? [String] ?? []
        findings = (d["findings"] as? [[String: Any]] ?? []).map {
            Finding(rule: $0["rule"] as? String ?? "", severity: $0["severity"] as? String ?? "info",
                    category: $0["category"] as? String ?? "", message: $0["message"] as? String ?? "",
                    slides: $0["slides"] as? [Int] ?? [])
        }
    }

    /// The findings worth listing first: critical, then warnings, in the check's order.
    func top(_ limit: Int) -> [Finding] {
        Array(findings.filter { $0.severity != "info" }.prefix(limit))
    }

    /// What publishing exposes without being a fault: shown beside the findings, never scored.
    var notices: [Finding] { findings.filter { $0.rule == "hidden_slides" } }

    static func line(_ finding: Finding) -> String {
        guard !finding.slides.isEmpty else { return finding.message }
        return finding.message + " · 슬라이드 " + finding.slides.map(String.init).joined(separator: ", ")
    }

    /// One line for the confirmation's text, read by VoiceOver with the rest of the alert.
    var headline: String {
        var counts = [String]()
        if critical > 0 { counts.append("위험 \(critical)건") }
        counts.append("경고 \(warnings)건")
        return "게시 전 자동 점검 \(score)점 (\(label)) · " + counts.joined(separator: " · ")
    }
}

/// What the pre-publish check produced: a score, or why there is none.
enum PublishCheckOutcome: Equatable {
    case scored(PublishQuality)
    case failed(String)
}

/// A check's outcome and the folder it read: `digest` is the audience files' digest, the same
/// before and after the check ran, or nil when the files changed meanwhile or could not be read.
struct CheckedBundle: Equatable {
    var outcome: PublishCheckOutcome
    var digest: String?
}

@MainActor enum PublishCheck {
    /// Replaced by the checks to observe or fail the core call.
    /// Runs on the core's own check queue, beside the library calls, so it can start while the
    /// destination sheet is open.
    static var runner: ([String: Any]) async throws -> Any = { try await CoreBridge.call("publish_check", $0) }
    /// Replaced by the checks to observe the offscreen browser measurement or stand in for it.
    static var renderer: (URL) async -> PublishRenderResult = { await PublishRender.measure(folder: $0) }
    /// The usual longest wait: the browser measurement and the core's 20-second limit. The folder
    /// digests around them and a re-check after a change are outside it.
    static var limit: Int { Int(PublishRender.budget) + 20 }
    /// Shown when the folder kept changing while it was checked.
    static let changedReason = "점검하는 동안 게시할 파일이 바뀌어, 점검한 파일과 올릴 파일이 같지 않습니다."

    /// The deck's own notes ship in the bundle (the confirmation warns about the same decks).
    static func exposesNotes(_ draft: Deck) -> Bool {
        !(draft.editable && !draft.isRemarpHTML && !draft.isForeignPage)
    }

    /// The core request: the folder, the presenter's notes (private edits on this Mac included),
    /// each slide's known text, and the authored notes only when they are published.
    static func request(folder: URL, draft: Deck, presenter: [Slide]) -> [String: Any] {
        var request: [String: Any] = [
            "folder": folder.path,
            "slides": presenter.map { slide -> [String: Any] in
                let texts = slide.texts.map(\.text).joined(separator: " ")
                return ["title": slide.title, "notes": slide.notes, "text": texts.isEmpty ? slide.body : texts]
            },
        ]
        if exposesNotes(draft) { request["public_notes"] = draft.slides.map(\.notes) }
        return request
    }

    /// The browser measurement first, then the static score that weighs it.
    static func run(folder: URL, draft: Deck) async -> PublishCheckOutcome {
        let render = await renderer(folder)
        var body = request(folder: folder, draft: draft, presenter: NoteOverrides.slides(of: draft))
        body["render"] = render.request
        do {
            let reply = try await runner(body)
            guard let quality = PublishQuality(reply) else { return .failed("점검 결과를 읽지 못했습니다.") }
            return .scored(quality)
        } catch {
            return .failed(reason((error as? CoreError)?.localizedDescription ?? error.localizedDescription))
        }
    }

    /// One digest of an upload snapshot: every path with its content hash, in the snapshot's order.
    nonisolated static func digest(_ files: [AudienceFile]) -> String {
        sha256Hex(files.map { $0.path + "\u{0}" + $0.hash }.joined(separator: "\n"))
    }

    nonisolated static func digest(of folder: URL) async -> String? {
        try? await Task.detached { digest(try AudienceFile.snapshot(folder, keepingData: false)) }.value
    }

    /// `run`, with the folder's digest read before and after it, through the upload snapshot's walk.
    static func checked(folder: URL, draft: Deck) async -> CheckedBundle {
        let before = await digest(of: folder)
        let outcome = await run(folder: folder, draft: draft)
        let after = await digest(of: folder)
        return CheckedBundle(outcome: outcome, digest: before != nil && before == after ? before : nil)
    }

    /// Whether `checked` describes exactly the files about to be uploaded.
    nonisolated static func matches(_ checked: CheckedBundle, _ files: [AudienceFile]) -> Bool {
        checked.digest != nil && checked.digest == digest(files)
    }

    /// The failure shown in the card: one of a few fixed sentences, never the error's own text,
    /// which could quote a file name, a path or a Python message.
    static func reason(_ message: String) -> String {
        if message.hasPrefix("시간 초과") { return "점검이 제한 시간(20초) 안에 끝나지 않았습니다." }
        if message == "게시할 폴더를 찾을 수 없습니다." { return message }
        if message.hasPrefix("Python") || message.contains("python3") { return "점검에 필요한 Python을 실행하지 못했습니다." }
        return "점검 도중 오류가 발생했습니다."
    }

    /// The paragraph that leads the confirmation's text.
    static func summary(_ outcome: PublishCheckOutcome) -> String {
        switch outcome {
        case .scored(let quality):
            return quality.headline + "\n\n"
        case .failed:
            return "게시 전 자동 점검을 실행하지 못했습니다. 게시는 계속할 수 있습니다.\n\n"
        }
    }
}

/// The score card in the final publish confirmation, in the Astryx light roles the home uses.
@MainActor final class PublishQualityCard: NSView {
    static let findingLimit = 4
    private(set) var lines: [String] = []

    init(_ outcome: PublishCheckOutcome, width: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 0))
        appearance = NSAppearance(named: .aqua)
        wantsLayer = true
        let inset = HomeTheme.space(3)
        let inner = width - 2 * inset
        var rows = [NSTextField]()
        let badge = NSTextField(labelWithString: "")
        let title: String
        let subtitle: String
        let tone: (NSColor, NSColor)
        switch outcome {
        case .scored(let quality):
            badge.stringValue = "\(quality.score)"
            title = "게시 전 자동 점검 · \(quality.label)"
            var counts = [String]()
            if quality.critical > 0 { counts.append("위험 \(quality.critical)건") }
            counts.append("경고 \(quality.warnings)건")
            subtitle = counts.joined(separator: " · ") + " · 100점 만점" + (quality.partial ? " · 일부 항목 검사 불가" : "")
            tone = Self.tone(quality.grade)
            let top = quality.top(Self.findingLimit)
            for finding in top {
                let line = "• " + PublishQuality.line(finding)
                lines.append(line)
                rows.append(HomeTheme.label(line, color: finding.severity == "critical" ? HomeTheme.textError : HomeTheme.textPrimary,
                                            wraps: true))
            }
            var notes = [String]()
            if top.isEmpty { notes.append("자동 점검에서 찾은 문제가 없습니다.") }
            let rest = quality.findings.filter { $0.severity != "info" }.count - top.count
            if rest > 0 { notes.append("외 \(rest)건") }
            if let cap = quality.caps.first { notes.append(cap) }
            notes += quality.notices.map(PublishQuality.line)
            for note in notes {
                lines.append(note)
                rows.append(HomeTheme.label(note, color: HomeTheme.textSecondary, wraps: true))
            }
        case .failed(let reason):
            badge.stringValue = "–"
            title = "게시 전 자동 점검을 실행하지 못했습니다"
            subtitle = "게시는 계속할 수 있습니다."
            tone = (HomeTheme.muted, HomeTheme.textSecondary)
            lines = [reason]
            rows.append(HomeTheme.label(reason, color: HomeTheme.textSecondary, wraps: true))
        }
        rows.append(HomeTheme.label("점수가 낮아도 게시할 수 있습니다. 화면 표시는 브라우저로 열어 확인하지만 내용의 정확성과 용어는 확인하지 않으며 글자 넘침은 추정입니다.",
                                    font: HomeTheme.captionFont, color: HomeTheme.textSecondary, wraps: true))

        badge.font = .systemFont(ofSize: 20, weight: .semibold)
        badge.alignment = .center
        badge.textColor = tone.1
        let pill = NSView(frame: NSRect(x: 0, y: 0, width: 52, height: 40))
        pill.wantsLayer = true
        pill.layer?.backgroundColor = tone.0.cgColor
        pill.layer?.cornerRadius = HomeTheme.radiusElement
        badge.frame = NSRect(x: 0, y: 8, width: 52, height: 24)
        pill.addSubview(badge)
        let heading = HomeTheme.label(title, font: HomeTheme.headingFont, wraps: true)
        let detail = HomeTheme.label(subtitle, font: HomeTheme.captionFont, color: HomeTheme.textSecondary, wraps: true)
        let textX = inset + 52 + HomeTheme.space(3)
        let textWidth = width - textX - inset
        let headingHeight = Self.height(heading, width: textWidth)
        let detailHeight = Self.height(detail, width: textWidth)
        let top = max(40, headingHeight + 2 + detailHeight)

        var y = inset
        var placed = [(NSView, NSRect)]()
        for row in rows.reversed() {
            let height = Self.height(row, width: inner)
            placed.append((row as NSView, NSRect(x: inset, y: y, width: inner, height: height)))
            y += height + HomeTheme.space(1)
        }
        y += HomeTheme.space(1)
        placed.append((pill, NSRect(x: inset, y: y + top - 40, width: 52, height: 40)))
        placed.append((detail as NSView, NSRect(x: textX, y: y, width: textWidth, height: detailHeight)))
        placed.append((heading as NSView, NSRect(x: textX, y: y + detailHeight + 2, width: textWidth, height: headingHeight)))
        y += top + inset
        frame.size.height = ceil(y)
        for (view, rect) in placed {
            view.frame = rect
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(([title, subtitle] + lines).joined(separator: "\n"))
    }

    required init?(coder: NSCoder) { fatalError("PublishQualityCard is built in code") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = HomeTheme.surface.cgColor
        layer?.borderColor = HomeTheme.border.cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = HomeTheme.radiusContainer
    }

    /// Badge surface and text: blue for good, amber for review, red for fix and risk.
    static func tone(_ grade: String) -> (NSColor, NSColor) {
        switch grade {
        case "good": return (HomeTheme.selection, HomeTheme.selectionText)
        case "review": return (HomeTheme.warningSurface, HomeTheme.textWarning)
        default: return (HomeTheme.errorSurface, HomeTheme.textError)
        }
    }

    private static func height(_ label: NSTextField, width: CGFloat) -> CGFloat {
        label.preferredMaxLayoutWidth = width
        let bounds = NSRect(x: 0, y: 0, width: width, height: 10_000)
        return ceil(max(label.cell?.cellSize(forBounds: bounds).height ?? 0, label.fittingSize.height))
    }
}
