import AppKit

@MainActor final class PresentationAssistDialog: NSObject, NSTextFieldDelegate {
    typealias Input = PresentationAssist.Input
    typealias Proposal = PresentationAssist.Proposal
    private let setup = NSAlert()
    private let scope = NSPopUpButton()
    private let backend = NSPopUpButton()
    private let model = NSTextField()
    private let instruction = NSTextField()
    private let count = NSTextField(wrappingLabelWithString: "")
    private let details = NSTextField(wrappingLabelWithString: "")
    private let inputs: [Input]
    private let index: Int
    private var api: Bool { backend.indexOfSelectedItem == 1 }
    private var requested: [Input] {
        inputs.filter { $0.hasContent && (scope.indexOfSelectedItem == 1 || $0.index == index) }
    }

    init(inputs: [Input], index: Int) {
        self.inputs = inputs
        self.index = index
        super.init()
    }

    private func column(_ views: [NSView], width: CGFloat) -> NSView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        for view in views { view.widthAnchor.constraint(equalToConstant: width).isActive = true }
        stack.frame.size = stack.fittingSize
        return stack
    }

    func configure() -> ([Input], PresentationAssist.Options)? {
        setup.messageText = "Claude로 발표 보완"
        setup.informativeText = "선택한 장의 제목·본문 텍스트와 현재 노트, 요청 사항을 Claude에 보냅니다. 원본 파일·이미지·스크립트는 제외합니다. 결과를 검토한 뒤 적용할 수 있습니다."
        setup.addButton(withTitle: "요청 보내기")
        setup.addButton(withTitle: "취소").keyEquivalent = "\u{1b}"
        scope.addItems(withTitles: ["현재 슬라이드 (\(index + 1)장)", "전체 슬라이드 (\(inputs.count)장)"])
        backend.addItems(withTitles: ["Claude Code (CLI)", "Claude API (직접 호출 · 별도 과금)"])
        for popup in [scope, backend] {
            popup.target = self
            popup.action = #selector(updateOptions)
        }
        model.placeholderString = "Claude API 모델 ID · 예: claude-sonnet-5-5"
        model.setAccessibilityLabel("Claude API 모델 ID")
        model.delegate = self
        instruction.placeholderString = "요청 사항 (선택) · 예: 처음 듣는 청중에게 쉽게 설명"
        instruction.setAccessibilityLabel("요청 사항")
        instruction.delegate = self
        details.font = .systemFont(ofSize: 12)
        details.textColor = .secondaryLabelColor
        details.heightAnchor.constraint(equalToConstant: 48).isActive = true
        count.heightAnchor.constraint(equalToConstant: 34).isActive = true
        count.font = .systemFont(ofSize: 13, weight: .medium)
        updateOptions()
        setup.accessoryView = column([scope, count, backend, model, details, instruction], width: 430)
        guard setup.runModal() == .alertFirstButtonReturn else { return nil }
        let shortened = requested.filter(\.willBeShortened)
        if !shortened.isEmpty {
            let numbers = shortened.prefix(10).map { String($0.index + 1) }.joined(separator: ", ")
            let pages = shortened.count > 10 ? numbers + " 외 \(shortened.count - 10)장" : numbers
            guard Dialogs.alert("일부 내용만 전송되는 슬라이드가 있습니다",
                                "대상 슬라이드: \(pages)\n각 장에서 제목은 처음 300자, 본문은 12,000자, 노트는 8,000자까지 보냅니다.",
                                ok: "이대로 보내기", cancel: "취소") else { return nil }
        }
        let path: String
        let modelID: String
        if api {
            path = ""
            modelID = model.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard PresentationAssist.validAPIModel(modelID) else { return nil }
        } else {
            guard let executable = Dialogs.agentExecutable(for: "Claude") else { return nil }
            path = executable
            modelID = Settings.agentModel("Claude")
        }
        return (requested, .init(backend: api ? "api" : "cli", executable: path,
                                 model: modelID, instruction: instruction.stringValue))
    }

    func controlTextDidChange(_ notification: Notification) { updateOptions() }

    @objc private func updateOptions() {
        let rows = requested
        let n = rows.count
        let skipped = (scope.indexOfSelectedItem == 1 ? inputs.count : 1) - n
        count.stringValue = "Claude 요청 \(n)회" + (skipped > 0 ? " · 텍스트와 노트가 없는 \(skipped)장 제외" : "")
        if rows.contains(where: { $0.usesPDFText }) { count.stringValue += " · PDF 추출 텍스트 포함" }
        model.isEnabled = api
        details.stringValue = api
            ? "모델 ID를 입력하세요. Slidory가 실행하는 Python에 anthropic SDK가 필요합니다. 실행 환경에 ANTHROPIC_API_KEY를 설정하세요. API 사용료는 별도입니다."
            : "AI 설정의 Claude Code 실행 파일과 모델을 사용합니다. CLI가 없으면 Claude API를 선택할 수 있습니다."
        let id = model.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let valid = PresentationAssist.validAPIModel(id)
        if api && !id.isEmpty && !valid {
            details.stringValue = "claude-로 시작하는 모델 ID를 입력하세요. 영문 소문자, 숫자, 마침표, 하이픈을 사용할 수 있습니다."
        }
        let tooLong = instruction.stringValue.unicodeScalars.count > 2_000
        if tooLong { details.stringValue = "요청 사항을 2,000자 이내로 줄여 주세요." }
        setup.buttons[0].isEnabled = n > 0 && !tooLong && (!api || valid)
    }

    func generate(in window: NSWindow, inputs: [Input], options: PresentationAssist.Options,
                  current: @escaping () -> Bool) async -> [Proposal] {
        let progress = NSAlert()
        progress.messageText = "Claude로 발표 보완 중…"
        progress.informativeText = "취소하면 남은 요청을 중단하고 결과를 버립니다. 이미 보낸 요청은 처리될 수 있습니다."
        progress.addButton(withTitle: "취소").keyEquivalent = "\u{1b}"
        let label = NSTextField(labelWithString: "")
        let bar = NSProgressIndicator()
        bar.isIndeterminate = false
        bar.maxValue = Double(inputs.count)
        progress.accessoryView = column([label, bar], width: 360)
        return await withCheckedContinuation { continuation in
            var results: [Proposal] = []
            let job = Task { @MainActor in
                let output = await PresentationAssist.run(inputs, total: self.inputs.count, options: options,
                                                         current: current, progress: { done, slide in
                    bar.doubleValue = Double(done)
                    label.stringValue = "\(done + 1) / \(inputs.count) 요청 중 · 슬라이드 \(slide + 1)"
                })
                guard !Task.isCancelled else { return }
                results = output
                window.endSheet(progress.window, returnCode: .OK)
            }
            progress.beginSheetModal(for: window) { response in
                job.cancel()
                continuation.resume(returning: response == .OK ? results : [])
            }
        }
    }

    private let review = NSAlert()
    private let pages = NSPopUpButton()
    private let include = NSButton(checkboxWithTitle: "이 장에 적용", target: nil, action: nil)
    private let preview = NSTextView()
    private var proposals: [Proposal] = []
    private var selected = Set<Int>()

    func choose(_ results: [Proposal]) -> (slides: [Proposal], advance: Bool)? {
        proposals = results
        let failures = results.filter { $0.error != nil }.count
        review.messageText = "발표 보완 검토 · 성공 \(results.count - failures)장 · 실패 \(failures)장"
        review.informativeText = "기존 노트가 있는 장은 선택을 해제했습니다. 선택한 장의 노트와 카드는 이 Mac의 작업본에만 저장합니다. 원래 노트로 되돌릴 수 있습니다."
        review.addButton(withTitle: "선택 적용")
        review.addButton(withTitle: "취소").keyEquivalent = "\u{1b}"
        for (i, result) in results.enumerated() {
            let title = result.input.title.replacingOccurrences(of: "\n", with: " ")
            pages.addItem(withTitle: "\(result.input.index + 1)장  \(title.prefix(40))" + (result.error == nil ? "" : " · 실패"))
            if result.selectedByDefault { selected.insert(i) }
        }
        pages.target = self
        pages.action = #selector(showResult)
        include.target = self
        include.action = #selector(toggle)
        let all = NSButton(title: "성공한 장 전체 선택", target: self, action: #selector(selectAllResults))
        let none = NSButton(title: "전체 해제", target: self, action: #selector(clear))
        let row = NSStackView(views: [include, NSView(), all, none])
        let advance = NSButton(checkboxWithTitle: "단계가 없는 장에서 ↓로 발표 큐 진행", target: nil, action: nil)
        advance.toolTip = "Remarp와 정적 HTML에서 사용합니다. 자체 키 동작이 있는 HTML은 기존 진행을 따릅니다."
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 500, height: 260))
        scroll.heightAnchor.constraint(equalToConstant: 260).isActive = true
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        preview.frame = scroll.bounds
        preview.autoresizingMask = [.width]
        preview.textContainer?.widthTracksTextView = true
        preview.isEditable = false
        preview.isRichText = false
        preview.font = .systemFont(ofSize: 13)
        preview.textContainerInset = NSSize(width: 8, height: 8)
        scroll.documentView = preview
        review.accessoryView = column([pages, row, scroll, advance], width: 500)
        showResult()
        guard review.runModal() == .alertFirstButtonReturn else { return nil }
        return (selected.sorted().map { results[$0] }, advance.state == .on)
    }

    @objc private func showResult() {
        let i = pages.indexOfSelectedItem
        let result = proposals[i]
        include.isEnabled = result.error == nil
        include.state = selected.contains(i) ? .on : .off
        review.buttons[0].title = "선택 적용 (\(selected.count)장)"
        review.buttons[0].isEnabled = !selected.isEmpty
        for (index, item) in pages.itemArray.enumerated() {
            item.state = selected.contains(index) ? .on : .off
        }
        let cards = result.cards.enumerated().map { step, card in
            (step == 0 ? "시작" : "↓ \(step)") + "   " + card
        }
        let original = result.input.notes.isEmpty ? "없음" : result.input.notes
        preview.string = result.error ?? "휴대폰 키워드 카드\n\(cards.joined(separator: "\n"))\n\n제안 노트\n\(result.notes)\n\n기존 노트\n\(original)"
        preview.scrollRangeToVisible(NSRange(location: 0, length: 0))
    }

    @objc private func toggle() {
        if include.state == .on { selected.insert(pages.indexOfSelectedItem) }
        else { selected.remove(pages.indexOfSelectedItem) }
        showResult()
    }

    @objc private func selectAllResults() {
        selected = Set(proposals.indices.filter { proposals[$0].error == nil })
        showResult()
    }

    @objc private func clear() {
        selected.removeAll()
        showResult()
    }
}
