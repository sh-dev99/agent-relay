import AppKit
import ApplicationServices

struct ProjectTarget: Decodable {
    let name: String
    let path: String
    let requirePath: Bool
    let video: String?
}

struct Request: Decodable {
    let mode: String
    let match: String
    let body: String
    let dryRun: Bool
    let exact: Bool?
    var project: ProjectTarget? = nil

    func matches(_ title: String) -> Bool {
        exact == true ? exactName(title, match) : title.localizedCaseInsensitiveContains(match)
    }
}

struct RelayError: Error {
    // relay.py の AX_INPUT_TARGET_CHANGED と同じ値。
    static let inputTargetChangedCode: Int32 = 5

    let message: String
    let code: Int32

    init(_ message: String, code: Int32 = 1) {
        self.message = message
        self.code = code
    }
}

var accessibilityDisabled = false

func axResult(_ result: AXError) -> AXError {
    if result == .apiDisabled { accessibilityDisabled = true }
    return result
}

func executionOrigin() -> String {
    var pid = getppid()
    var nearest = ""
    let wrappers: Set<String> = ["swift", "swift-frontend", "zsh", "bash", "sh", "fish", "env"]
    for _ in 0..<20 where pid > 1 {
        if let app = NSRunningApplication(processIdentifier: pid),
           app.bundleURL?.pathExtension == "app", let name = app.localizedName {
            return nearest.isEmpty || nearest == name ? name : "\(name) / \(nearest)"
        }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { break }
        let name = withUnsafeBytes(of: &info.pbi_comm) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        if nearest.isEmpty && !wrappers.contains(name) && !name.hasPrefix("python") {
            nearest = name
        }
        pid = pid_t(info.pbi_ppid)
    }
    return nearest.isEmpty ? "親アプリ名を取得できません（親 PID \(getppid())）" : nearest
}

func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
    var value: CFTypeRef?
    guard !accessibilityDisabled,
          axResult(AXUIElementCopyAttributeValue(element, name as CFString, &value)) == .success else {
        return nil
    }
    return value as? T
}

func role(_ element: AXUIElement) -> String {
    attribute(element, kAXRoleAttribute) ?? ""
}

func children(_ element: AXUIElement) -> [AXUIElement] {
    attribute(element, kAXChildrenAttribute) ?? []
}

func descendants(_ root: AXUIElement) -> [AXUIElement] {
    var result = [AXUIElement]()
    var pending = [root]
    var visited = Set<AXUIElement>()
    while let element = pending.popLast() {
        guard visited.insert(element).inserted else { continue }
        result.append(element)
        pending.append(contentsOf: children(element).reversed())
    }
    return result
}

func labels(_ element: AXUIElement, includingValue: Bool = false) -> [String] {
    var keys = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXIdentifierAttribute]
    if includingValue { keys.append(kAXValueAttribute) }
    return keys.compactMap { key in
        let value: String? = attribute(element, key)
        return value?.trimmingCharacters(in: .whitespacesAndNewlines)
    }.filter { !$0.isEmpty }
}

func labelKey(_ value: String) -> String {
    value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                  locale: Locale(identifier: "en_US_POSIX"))
        .components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
}

func sameTitle(_ first: String, _ second: String) -> Bool {
    first.compare(second, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
}

func exactName(_ first: String, _ second: String) -> Bool {
    first.utf8.elementsEqual(second.utf8)
}

func isCurrent(_ element: AXUIElement) -> Bool {
    let text: String? = attribute(element, "AXARIACurrent")
    let flag: Bool? = attribute(element, "AXARIACurrent")
    return text?.lowercased() == "true" || text?.lowercased() == "page" || flag == true
}

let composerNames = Set([
    "Message", "Message input", "Chat input", "Message composer", "Type a message",
    "Describe the scene you want to build", "メッセージ", "メッセージ入力",
    "メッセージを入力", "作りたいシーンを説明してください",
].map(labelKey))
let submitNames = Set([
    "Send", "Send message", "Send button", "Submit message", "Queue", "Queue message",
    "Queue button", "Add to queue", "Add message to queue", "送信", "メッセージを送信",
    "キューに追加", "キューに入れる", "順番待ちに追加", "順番待ちに入れる",
].map(labelKey))

struct WindowElements {
    let all: [AXUIElement]
    var buttons = [AXUIElement]()
    var destinations = [AXUIElement]()
    var fields = [AXUIElement]()
    var headings = [AXUIElement]()

    init(_ window: AXUIElement) {
        all = descendants(window)
        for element in all {
            switch role(element) {
            case "AXButton", "AXToggleButton":
                buttons.append(element)
                destinations.append(element)
            case "AXLink", "AXRadioButton", "AXTab":
                destinations.append(element)
            case "AXTextArea", "AXTextField", "AXTextEntryArea":
                fields.append(element)
            case "AXHeading":
                headings.append(element)
            default:
                break
            }
        }
    }

    func composers() -> [AXUIElement] {
        fields.filter { field in
            var names = labels(field)
            if let placeholder: String = attribute(field, "AXPlaceholderValue") {
                names.append(placeholder)
            }
            return names.contains { composerNames.contains(labelKey($0)) }
        }
    }

    func submitButtons() -> [AXUIElement] {
        buttons.filter { button in
            labels(button, includingValue: true).contains { submitNames.contains(labelKey($0)) }
        }
    }

    func diagnostic(_ search: String, matches: Int, scanned: String, omitting body: String) -> String {
        var names = [String]()
        for button in buttons {
            let name = labels(button).first {
                body.isEmpty || !$0.contains(body)
            } ?? "ラベルなし"
            let line = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let brief = String(line.prefix(70))
            if !brief.isEmpty && !names.contains(brief) { names.append(brief) }
            if names.count == 10 { break }
        }
        let list = names.isEmpty ? "なし" : names.joined(separator: " / ")
        return "探索対象「\(search)」の一致候補 \(matches) 件（\(scanned)）。ボタンのラベル（最大10件）: \(list)"
    }
}

func classes(_ element: AXUIElement) -> [String] {
    attribute(element, "AXDOMClassList") ?? []
}

func enabled(_ element: AXUIElement) -> Bool {
    attribute(element, kAXEnabledAttribute) == true
}

func waitFor<T>(_ seconds: TimeInterval, _ find: () -> T?) -> T? {
    let deadline = ProcessInfo.processInfo.systemUptime + seconds
    repeat {
        if let result = find() { return result }
        if accessibilityDisabled { return nil }
        // WebView の更新を待つ間、通知を受け取れるようにする。
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.12))
    } while ProcessInfo.processInfo.systemUptime < deadline
    return nil
}

func headingNames(_ heading: AXUIElement) -> [String] {
    labels(heading, includingValue: true) + descendants(heading).dropFirst().flatMap {
        role($0) == "AXStaticText" ? labels($0, includingValue: true) : []
    }
}

func chatTitle(_ button: AXUIElement) -> String? {
    // チャットのボタン名は、同じ行の題名（aria-labelledby）から取られる。
    let names = labels(button, includingValue: true)
    guard !names.isEmpty else { return nil }
    var row: AXUIElement? = button
    for _ in 0..<13 {
        guard let element = row else { return nil }
        if classes(element).contains("group/session") || classes(element).contains("group/menu-sub-item") || ["AXListItem", "AXRow"].contains(role(element)) {
            var pending = children(element)
            var visited = Set<AXUIElement>()
            while let node = pending.popLast() {
                guard visited.insert(node).inserted else { continue }
                let kind = role(node)
                if (kind == "AXButton" || kind == "AXLink") && !CFEqual(node, button) { continue }
                if ["AXList", "AXListItem", "AXRow"].contains(kind) { continue }
                if kind == "AXStaticText", let text = labels(node, includingValue: true).first(where: { text in
                    names.contains { sameTitle($0, text) }
                }) { return text }
                pending.append(contentsOf: children(node))
            }
            return nil
        }
        row = attribute(element, kAXParentAttribute)
    }
    return nil
}

func newChatVideo(_ button: AXUIElement) -> String? {
    let prefixes = ["New chat about ", "Start a new chat about ", "New chat for ", "New chat: ",
                    "新しいチャット: ", "新規チャット: "]
    let suffixes = ["について新しいチャット", "の新しいチャット", "の新規チャット"]
    return labels(button, includingValue: true).lazy.compactMap { name -> String? in
        for prefix in prefixes {
            if let range = name.range(of: prefix, options: [.anchored, .caseInsensitive, .widthInsensitive]) {
                return String(name[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        for suffix in suffixes where name.hasSuffix(suffix) {
            return String(name.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }.first
}

func destinations(_ request: Request, _ elements: WindowElements) -> [(AXUIElement, String)] {
    return elements.destinations.compactMap { button in
        let names = labels(button, includingValue: true)
        if request.mode == "chat" && !names.contains(where: request.matches) { return nil }
        if request.mode == "new" && request.exact != true &&
            !names.contains(where: request.matches) { return nil }
        let title = request.mode == "new" ? newChatVideo(button) : chatTitle(button)
        guard let title, request.matches(title) else { return nil }
        return (button, title)
    }
}

func requireEmpty(_ field: AXUIElement, chat: String, hasSubmit: Bool = false) throws {
    guard let draft: String = attribute(field, kAXValueAttribute) else {
        throw RelayError("「\(chat)」の入力欄を読み取れません。画面で確認してください。")
    }
    guard draft.isEmpty && !hasSubmit else {
        let preview = String(draft.prefix(30)).debugDescription + (draft.count > 30 ? "…" : "")
        throw RelayError("「\(chat)」に下書きがあります（先頭30文字まで: \(preview)）。画面で確認してください。")
    }
}

func setBody(_ body: String, in field: AXUIElement, checkDestination: () throws -> Void) throws {
    var writable = DarwinBoolean(false)
    let valueAttribute = kAXValueAttribute as CFString
    let writableResult = axResult(AXUIElementIsAttributeSettable(field, valueAttribute, &writable))
    guard writableResult == .success, writable.boolValue else {
        throw RelayError("リモスタの入力欄の AXValue を変更できません（AX \(writableResult.rawValue)）。")
    }
    try checkDestination()
    // WebKit は編集状態で AXValue を設定するとき、エディター経由で input イベントを発生させる。
    if attribute(field, kAXFocusedAttribute) != true {
        let focus = axResult(AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue))
        guard focus == .success || focus == .cannotComplete,
              waitFor(1, { attribute(field, kAXFocusedAttribute) == true ? true : nil }) == true else {
            throw RelayError("リモスタの入力欄にフォーカスできません（AX \(focus.rawValue)）。")
        }
    }
    try checkDestination()
    guard attribute(field, kAXFocusedAttribute) == true else {
        throw RelayError("本文の入力直前にフォーカスが移りました。入力欄を確認してください。")
    }
    let result = axResult(AXUIElementSetAttributeValue(field, valueAttribute, body as CFString))
    guard result == .success || result == .cannotComplete else {
        throw RelayError("本文を入力できません（AX \(result.rawValue)）。入力欄を確認してください。")
    }
}

private func isConversation(_ element: AXUIElement) -> Bool {
    classes(element).contains("scroll-fade-b") || attribute(element, kAXTitleAttribute) == "Conversation" ||
        attribute(element, kAXDescriptionAttribute) == "Conversation"
}

func visibleCopies(of body: String, in elements: [AXUIElement]) -> Int? {
    // 順番待ちの表示と入力欄は会話本文に含めない。
    let conversations = elements.filter(isConversation)
    guard conversations.count == 1, let conversation = conversations.first else { return nil }
    let userBubbles = descendants(conversation).filter { element in
        classes(element).contains("*:data-[slot=bubble-content]:bg-secondary")
    }
    return userBubbles.filter { bubble in
        descendants(bubble).contains {
            role($0) == "AXStaticText" && attribute($0, kAXValueAttribute) == body
        }
    }.count
}

func press(_ button: AXUIElement, stillValid: () -> Bool) -> AXError {
    guard stillValid(), enabled(button) else { return .invalidUIElement }
    return axResult(AXUIElementPerformAction(button, kAXPressAction as CFString))
}

let remocnBundle = "com.remocn.remocn-studio"

private enum NavigationAX {
    // 実機のAXダンプで追加・照合するラベル、ロール、クラス。
    static let projects = "Projects"
    static let projectListClosed = "Show the project list"
    static let projectListOpen = "Hide the project list"
    static let showVideos = "Show videos"
    static let hideVideos = "Hide videos"
    static let toggleVideos = "Toggle videos"
    static let newVideo = "New video"
    static let expandAllChats = "Expand all chats"
    static let collapseAllChats = "Collapse all chats"
    static let expandChats = ["Expand chats", "Show chats"]
    static let toggleChats = "Toggle chats"
    static let menuRow = "group/menu-item"
    static let projectRowClasses = [menuRow, "group/menu-sub-item"]
    static let rowRoles = ["AXListItem", "AXRow"]
    static let projectActionRoles = ["AXButton", "AXToggleButton", "AXLink", "AXRadioButton", "AXTab"]
    static let projectBoundary = [showVideos, hideVideos, toggleVideos, newVideo, expandAllChats, collapseAllChats]
    static let expandedAttributes = [kAXExpandedAttribute, "AXARIAExpanded"]
    static let selectedAttributes = [kAXSelectedAttribute, "AXARIASelected"]
}

private enum NavigationAction: String {
    case showProjects = "show-projects"
    case openProject = "open-project"
    case showVideos = "show-videos"
    case expandChats = "expand-chats"
    case expandVideoChats = "expand-video-chats"

    var label: String {
        switch self {
        case .showProjects: return "プロジェクト一覧の表示"
        case .openProject: return "対象プロジェクトを開く操作"
        case .showVideos: return "動画一覧の展開"
        case .expandChats: return "チャット一覧の一括展開"
        case .expandVideoChats: return "対象動画のチャット一覧の展開"
        }
    }
}

private struct NavigationStep {
    let action: NavigationAction
    let control: AXUIElement
}

private func ancestors(_ element: AXUIElement) -> [AXUIElement] {
    var path = [AXUIElement]()
    var next: AXUIElement? = element
    while let node = next, path.count < 24, !path.contains(node) {
        path.append(node)
        next = attribute(node, kAXParentAttribute)
    }
    return path
}

private func flag(_ element: AXUIElement, _ key: String) -> Bool? {
    if let value: Bool = attribute(element, key) { return value }
    let value: String? = attribute(element, key)
    if value == "true" { return true }
    if value == "false" { return false }
    return nil
}

private func named(_ element: AXUIElement, _ names: [String]) -> Bool {
    labels(element).contains { label in names.contains { exactName(label, $0) } }
}

private struct ProjectDisplay {
    let matches: [AXUIElement]
    let selectedCount: Int
    let isTargetOpen: Bool

    var hasConflictingSelection: Bool {
        selectedCount > 1 || (selectedCount == 1 && !isTargetOpen)
    }

    func allowsDestination(_ target: ProjectTarget) -> Bool {
        matches.count <= 1 && !hasConflictingSelection && (isTargetOpen || !target.requirePath)
    }

    init(_ target: ProjectTarget, window: AXUIElement, elements: WindowElements) {
        // Projects と同じ領域にある行を探し、動画リストを含む親までは広げない。
        let boundaries = elements.buttons.filter { named($0, NavigationAX.projectBoundary) }
        let excluded = Set(boundaries.flatMap(ancestors))
        let anchors = (elements.destinations + elements.headings).filter { named($0, [NavigationAX.projects]) }
        let regions = Set(anchors.flatMap { anchor in
            ancestors(anchor).prefix { !CFEqual($0, window) && !excluded.contains($0) }
        })
        let listOpen = elements.buttons.filter { named($0, [NavigationAX.projectListOpen]) }.count == 1
        var matched = [AXUIElement]()
        var selected = Set<AXUIElement>()
        var selectedMatches = Set<AXUIElement>()
        for control in elements.destinations where !regions.isEmpty || listOpen {
            guard NavigationAX.projectActionRoles.contains(role(control)) else { continue }
            let names = labels(control)
            guard !names.isEmpty else { continue }
            let path = ancestors(control)
            let inProjects = path.contains(where: regions.contains)
            // 実機の一覧行は行ロール・行クラスを持たないボタンなので、Projects 領域内なら自身を行とみなす。
            guard let row = path.first(where: {
                NavigationAX.rowRoles.contains(role($0)) ||
                    classes($0).contains { NavigationAX.projectRowClasses.contains($0) }
            }) ?? (inProjects ? control : nil) else { continue }
            let paths = (names + labels(row)).filter { $0.hasPrefix("/") }
            let pathMatches = !paths.isEmpty && paths.allSatisfy { exactName($0, target.path) }
            let nameMatches = names.contains { exactName($0, target.name) }
            guard inProjects || (listOpen && nameMatches && pathMatches) else { continue }
            let current = [control, row].contains { node in
                isCurrent(node) || NavigationAX.selectedAttributes.contains { flag(node, $0) == true }
            }
            if current { selected.insert(row) }
            if pathMatches || (nameMatches && paths.isEmpty && !target.requirePath) {
                matched.append(control)
                if current { selectedMatches.insert(row) }
            }
        }
        matches = matched
        selectedCount = selected.count
        let title: String = attribute(window, kAXTitleAttribute) ?? ""
        isTargetOpen = (selected.count == 1 && selectedMatches == selected) ||
            (selected.isEmpty && (exactName(title, target.path) ||
                                  (!target.requirePath && exactName(title, target.name))))
    }
}

private func navigationStep(_ request: Request, project: ProjectTarget, window: AXUIElement,
                            elements: WindowElements) throws -> NavigationStep? {
    func step(_ action: NavigationAction, _ controls: [AXUIElement]) throws -> NavigationStep {
        guard controls.count == 1, let control = controls.first, enabled(control) else {
            throw RelayError("\(action.label)に使う操作可能な要素を一意に確認できません（候補 \(controls.count) 件）。", code: 3)
        }
        return NavigationStep(action: action, control: control)
    }
    func expansionStates(_ control: AXUIElement) -> Set<Bool> {
        Set(NavigationAX.expandedAttributes.compactMap { flag(control, $0) })
    }

    let display = ProjectDisplay(project, window: window, elements: elements)
    guard display.matches.count <= 1, display.selectedCount <= 1 else {
        throw RelayError("完全名が一致するプロジェクト、または選択中のプロジェクトが複数あります。", code: 3)
    }
    let candidates = destinations(request, elements)
    if display.allowsDestination(project) && !candidates.isEmpty {
        guard candidates.count == 1, candidates.first.map({ enabled($0.0) }) == true else {
            throw RelayError("完全名が一致する操作可能な宛先を一意に確認できません（候補 \(candidates.count) 件）。", code: 3)
        }
        return nil
    }
    if !display.isTargetOpen {
        if !display.matches.isEmpty { return try step(.openProject, display.matches) }
        let show = elements.buttons.filter { named($0, [NavigationAX.projectListClosed]) }
        let hide = elements.buttons.filter { named($0, [NavigationAX.projectListOpen]) }
        if !show.isEmpty && hide.isEmpty { return try step(.showProjects, show) }
        let identity = project.requirePath ? "絶対パス" : "完全名"
        throw RelayError("プロジェクト一覧で「\(project.name)」の\(identity)が一致する行を確認できません。", code: 3)
    }

    let videos = elements.buttons.filter { named($0, [NavigationAX.showVideos, NavigationAX.hideVideos, NavigationAX.toggleVideos]) }
    // 選択中でも一覧画面のまま動画一覧が無い場合は、対象行を押して動画画面へ戻る。
    if videos.isEmpty && display.matches.count == 1 { return try step(.openProject, display.matches) }
    if videos.count > 1 {
        throw RelayError("動画一覧の表示ボタンが複数あります。", code: 3)
    }
    var unknownVideos = false
    if let control = videos.first {
        let show = named(control, [NavigationAX.showVideos])
        let hide = named(control, [NavigationAX.hideVideos])
        let states = expansionStates(control)
        if !hide && (states == [false] || (show && states.isEmpty)) {
            return try step(.showVideos, videos)
        }
        unknownVideos = states.count > 1 || (!show && !hide && states.isEmpty)
    }

    if request.mode == "chat" {
        let expand = elements.buttons.filter { named($0, [NavigationAX.expandAllChats]) }
        if !expand.isEmpty {
            guard !expand.contains(where: { named($0, [NavigationAX.collapseAllChats]) }) else {
                throw RelayError("チャット一覧の一括展開ボタンのラベルが一致しません。", code: 3)
            }
            return try step(.expandChats, expand)
        }
        if let video = project.video {
            let rows = Set(elements.destinations.compactMap { control -> AXUIElement? in
                guard let name = newChatVideo(control), exactName(name, video) else { return nil }
                return ancestors(control).first { classes($0).contains(NavigationAX.menuRow) }
            })
            if rows.count == 1, let row = rows.first {
                let controls = elements.buttons.filter { control in
                    ((named(control, NavigationAX.expandChats) && !expansionStates(control).contains(true)) ||
                     (named(control, [NavigationAX.toggleChats]) && expansionStates(control) == [false])) &&
                        ancestors(control).first { classes($0).contains(NavigationAX.menuRow) } == row
                }
                if !controls.isEmpty { return try step(.expandVideoChats, controls) }
            }
        }
    }
    if unknownVideos {
        throw RelayError("「\(NavigationAX.toggleVideos)」から動画一覧の展開状態を確認できません。", code: 3)
    }
    throw RelayError("「\(project.name)」で完全名が一致する宛先、または展開できる一覧を確認できません。", code: 3)
}

private func preferredRemocnWindow(_ app: AXUIElement, windows: [AXUIElement]) -> AXUIElement? {
    attribute(app, kAXFocusedWindowAttribute) ?? attribute(app, kAXMainWindowAttribute)
        ?? (windows.count == 1 ? windows.first : nil)
}

func probeAX() throws -> [[String: String]] {
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: remocnBundle)
    guard apps.count == 1, let app = apps.first else {
        throw RelayError("リモスタが起動している状態で実行してください。", code: 3)
    }
    let axApp = AXUIElementCreateApplication(app.processIdentifier)
    _ = axResult(AXUIElementSetMessagingTimeout(axApp, 1))
    let windows: [AXUIElement] = attribute(axApp, kAXWindowsAttribute) ?? []
    guard let window = preferredRemocnWindow(axApp, windows: windows) else {
        throw RelayError("リモスタのウィンドウを特定できません（候補 \(windows.count) 件）。", code: 3)
    }
    let limit = 800
    let labelAttributes = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute,
                           kAXIdentifierAttribute, kAXSubroleAttribute, "AXPlaceholderValue"]
    let flags = NavigationAX.expandedAttributes + NavigationAX.selectedAttributes +
        [kAXEnabledAttribute, "AXARIACurrent", "AXARIAPressed"]
    let textInputs = ["AXTextArea", "AXTextField", "AXTextEntryArea", "AXSearchField", "AXSecureTextField"]
    var pending = [(window, "0")]
    var visited = Set<AXUIElement>()
    var rows = [[String: String]]()
    while rows.count < limit, let (element, path) = pending.popLast() {
        guard visited.insert(element).inserted else { continue }
        let kind = role(element)
        var row = ["path": path, "role": kind]
        let conversation = isConversation(element)
        if !conversation {
            for key in labelAttributes {
                if let value: String = attribute(element, key) { row[key] = String(value.prefix(240)) }
            }
            if kind == "AXToggleButton", let value: NSNumber = attribute(element, kAXValueAttribute) {
                row[kAXValueAttribute] = value.stringValue
            } else if kind == "AXStaticText", let parent: AXUIElement = attribute(element, kAXParentAttribute),
               NavigationAX.projectActionRoles.contains(role(parent)),
               let value: String = attribute(element, kAXValueAttribute) {
                row[kAXValueAttribute] = String(value.prefix(240))
            }
            let classNames = classes(element)
            if !classNames.isEmpty { row["AXDOMClassList"] = classNames.joined(separator: " ") }
            for key in flags {
                if let value: String = attribute(element, key) { row[key] = String(value.prefix(80)) }
                else if let value: Bool = attribute(element, key) { row[key] = String(value) }
            }
            if NavigationAX.projectActionRoles.contains(kind) {
                var names: CFArray?
                if axResult(AXUIElementCopyActionNames(element, &names)) == .success,
                   let actions = names as? [String] {
                    row["AXActions"] = actions.joined(separator: " ")
                }
            }
        }
        rows.append(row)
        if !conversation && !textInputs.contains(kind) {
            pending.append(contentsOf: children(element).enumerated().reversed().map {
                ($0.element, "\(path).\($0.offset)")
            })
        }
    }
    if !pending.isEmpty { rows.append(["note": "最大 \(limit) 要素まで表示しました。"]) }
    return rows
}

func run(_ request: Request, beforeInteraction: ((NSRunningApplication) -> String?)? = nil,
         beforeSend: (() -> String?)? = nil,
         report: (String) -> Void = { fputs($0 + "\n", stderr) }) throws -> [String: String] {
    guard AXIsProcessTrusted() else {
        accessibilityDisabled = true
        throw RelayError("")
    }
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: remocnBundle)
    guard apps.count == 1, let app = apps.first else {
        throw RelayError("リモスタを1つ起動してください。", code: 3)
    }
    let pid = app.processIdentifier
    let axApp = AXUIElementCreateApplication(pid)
    _ = axResult(AXUIElementSetMessagingTimeout(axApp, 1))
    var initialFrontmostPID: pid_t?
    if !request.dryRun {
        guard let frontmost = NSWorkspace.shared.frontmostApplication else {
            throw RelayError("前面のアプリを確認できないため待機します", code: 4)
        }
        if let reason = beforeInteraction?(frontmost) { throw RelayError(reason, code: 4) }
        initialFrontmostPID = frontmost.processIdentifier
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == initialFrontmostPID else {
            throw RelayError("前面のアプリが切り替わったため待機します", code: 4)
        }
    }
    var windowCount = 0
    func preferredWindow() -> AXUIElement? {
        let windows: [AXUIElement] = attribute(axApp, kAXWindowsAttribute) ?? []
        windowCount = windows.count
        return preferredRemocnWindow(axApp, windows: windows)
    }
    func inWindow(_ window: AXUIElement) -> Bool {
        guard !accessibilityDisabled, !app.isTerminated,
              let preferred = preferredWindow(), CFEqual(preferred, window) else { return false }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == initialFrontmostPID
    }
    func openChat(_ elements: WindowElements) -> String? {
        let activeTitles = elements.destinations.filter(isCurrent).compactMap(chatTitle)
        if activeTitles.count == 1 { return activeTitles.first }
        guard elements.headings.count == 1, let heading = elements.headings.first else { return nil }
        let title: String? = attribute(heading, kAXTitleAttribute)
        return title?.isEmpty == false ? title : headingNames(heading).first
    }
    func ensureSafeToSwitch(_ elements: WindowElements) throws {
        let fields = elements.composers()
        let otherFields = elements.fields.filter { field in
            let subrole: String? = attribute(field, kAXSubroleAttribute)
            let placeholder: String? = attribute(field, "AXPlaceholderValue")
            return subrole != "AXSearchField" && !named(field, ["Search"]) && placeholder != "Search"
        }
        if fields.count > 1 || (fields.isEmpty && openChat(elements) != nil && !otherFields.isEmpty) {
            let detail = elements.diagnostic("切り替え前の入力欄", matches: fields.count,
                                             scanned: "入力欄 \(elements.fields.count) 件", omitting: request.body)
            throw RelayError("切り替え前の入力欄を特定できません。 \(detail)", code: request.project != nil ? 3 : 1)
        }
        let canSubmit = elements.submitButtons().contains(where: enabled)
        let currentTitle = openChat(elements) ?? "現在のチャット"
        if let field = fields.first {
            try requireEmpty(field, chat: currentTitle, hasSubmit: canSubmit)
        } else if canSubmit {
            throw RelayError("「\(currentTitle)」に入力内容がある可能性があります。画面で確認してください。")
        }
    }

    var navigationWindow: AXUIElement?
    var openedProject = false
    if let project = request.project {
        guard let window = waitFor(2.5, preferredWindow) else {
            throw RelayError("リモスタのウィンドウを特定できません（候補 \(windowCount) 件）。", code: 3)
        }
        navigationWindow = window
        var completed = Set<NavigationAction>()
        while true {
            var reason = "プロジェクトを確認するウィンドウが切り替わりました。"
            let plan: (WindowElements, NavigationStep?)? = waitFor(completed.isEmpty ? 2.5 : 4) {
                guard preferredWindow() == window, request.dryRun || inWindow(window) else { return nil }
                let screen = WindowElements(window)
                do {
                    let next = try navigationStep(request, project: project, window: window, elements: screen)
                    if let next, completed.contains(next.action) {
                        reason = "\(next.action.label)の後、画面の変化を確認できません。"
                        return nil
                    }
                    if openedProject,
                       !ProjectDisplay(project, window: window, elements: screen).isTargetOpen,
                       // 動画画面にはプロジェクト行が無いので、動画一覧の境界ボタンがあれば開いたとみなす。
                       !screen.buttons.contains(where: { named($0, NavigationAX.projectBoundary) }) {
                        reason = "画面で対象プロジェクトが開いたことを確認できません。"
                        return nil
                    }
                    return (screen, next)
                } catch let error as RelayError {
                    reason = error.message
                    return nil
                } catch {
                    return nil
                }
            }
            guard let (screen, step) = plan else { throw RelayError(reason, code: 3) }
            guard let step else { break }
            if request.dryRun {
                report("\(step.action.label)を予定しています。")
                return ["status": "navigation-required", "target": request.match,
                        "project": project.name, "action": step.action.rawValue]
            }
            try ensureSafeToSwitch(screen)
            if let reason = beforeSend?() { throw RelayError(reason, code: 3) }
            let result = press(step.control) {
                guard inWindow(window),
                      let fresh = try? navigationStep(request, project: project, window: window,
                                                       elements: WindowElements(window)) else { return false }
                return fresh.action == step.action && CFEqual(fresh.control, step.control)
            }
            guard result == .success || result == .cannotComplete else {
                throw RelayError("\(step.action.label)を確認できません（AX \(result.rawValue)）。", code: 3)
            }
            completed.insert(step.action)
            if step.action == .openProject { openedProject = true }
        }
    }

    func projectAllowsDestination(_ window: AXUIElement, _ elements: WindowElements) -> Bool {
        guard let project = request.project else { return true }
        let display = ProjectDisplay(project, window: window, elements: elements)
        // 動画画面にはプロジェクト行が無いので、開いた後は動画一覧の境界ボタンがあれば開いているとみなす。
        let opened = display.isTargetOpen || elements.buttons.contains { named($0, NavigationAX.projectBoundary) }
        return display.allowsDestination(project) && (!openedProject || opened)
    }

    var latest: WindowElements?
    var candidates = [(AXUIElement, String)]()
    var fieldCount = 0
    let search = request.mode == "current" ? "現在のチャットの入力欄"
        : request.mode == "new" ? "動画の新規チャットボタン" : "既存チャットの宛先"
    let selection: (AXUIElement, WindowElements)? = waitFor(2.5) {
        guard let window = preferredWindow(), navigationWindow.map({ CFEqual($0, window) }) != false else {
            latest = nil
            return nil
        }
        let elements = WindowElements(window)
        latest = elements
        if request.mode == "current" {
            let fields = elements.composers()
            fieldCount = fields.count
            guard fields.count == 1, let field = fields.first,
                  request.dryRun || enabled(field) else { return nil }
        } else {
            candidates = destinations(request, elements)
            guard projectAllowsDestination(window, elements), candidates.count == 1,
                  let candidate = candidates.first, enabled(candidate.0) else { return nil }
        }
        return (window, elements)
    }
    guard let (window, initial) = selection else {
        guard let latest else {
            throw RelayError("探索対象「リモスタのウィンドウ」の候補 \(windowCount) 件。操作対象を特定できません。ボタンのラベル: 読み取り不可。", code: 3)
        }
        let isCurrentMode = request.mode == "current"
        let count = isCurrentMode ? fieldCount : candidates.count
        let scanned = isCurrentMode ? "入力欄 \(latest.fields.count) 件"
            : "宛先候補の部品 \(latest.destinations.count) 件"
        let detail = latest.diagnostic(search, matches: count, scanned: scanned, omitting: request.body)
        let reason = count == 0 ? "見つかりません。" : count > 1 ? "複数あり一件に絞れません。" : "操作できません。"
        throw RelayError("\(search)が\(reason) \(detail)", code: 3)
    }

    var target = "現在のチャット"
    var expectedTitle: String?
    var requireCurrentMarker = false
    if request.mode == "current" {
        if let current = initial.destinations.first(where: isCurrent), let title = chatTitle(current) {
            requireCurrentMarker = true
            expectedTitle = title
            target = title
        }
        if target == "現在のチャット", let title = openChat(initial) { target = title }
    } else {
        guard let (button, title) = candidates.first else { throw RelayError("宛先を特定できません。", code: 3) }
        target = title
        expectedTitle = title
        requireCurrentMarker = request.mode == "chat"
        if !request.dryRun {
            try ensureSafeToSwitch(initial)
            var selectionChanged = false
            func selectionMatches() -> Bool {
                if request.exact != true { return inWindow(window) }
                guard inWindow(window) else {
                    selectionChanged = true
                    return false
                }
                let screen = WindowElements(window)
                let fresh = destinations(request, screen)
                let same = projectAllowsDestination(window, screen) && fresh.count == 1 &&
                    fresh.first.map { CFEqual($0.0, button) } == true
                selectionChanged = !same
                return same
            }
            let result = press(button, stillValid: selectionMatches)
            if selectionChanged {
                throw RelayError("完全名が一致する宛先を開く直前に、画面の宛先が変わりました。", code: 3)
            }
            guard result == .success || result == .cannotComplete else {
                let detail = initial.diagnostic(search, matches: candidates.count,
                                                scanned: "宛先候補の部品 \(initial.destinations.count) 件",
                                                omitting: request.body)
                throw RelayError("宛先を開けませんでした（AX \(result.rawValue)）。 \(detail)")
            }
        }
    }
    if request.dryRun { return ["status": "dry-run", "target": target] }

    func isExpectedChat(in elements: WindowElements) -> Bool {
        guard projectAllowsDestination(window, elements) else { return false }
        guard let expectedTitle else { return true }
        let titleMatches = { (title: String) in
            request.exact == true ? request.matches(title) : sameTitle(title, expectedTitle)
        }
        if requireCurrentMarker {
            let active = elements.destinations.filter(isCurrent).compactMap(chatTitle)
            if request.exact == true {
                guard active.count == 1, let title = active.first, titleMatches(title),
                      destinations(request, elements).count == 1 else { return false }
            } else if !active.contains(where: titleMatches) {
                return false
            }
        }
        return elements.headings.contains { heading in
            let names = headingNames(heading)
            if request.mode != "new" { return names.contains(where: titleMatches) }
            let newChatNames = ["newchat", "新しいチャット", "新規チャット"]
            guard names.contains(where: { newChatNames.contains(labelKey($0)) }) else { return false }
            if request.exact != true { return true }
            // 新規チャットの見出しだけでは、どの動画の入力欄か識別できない。
            let videos = destinations(request, elements)
            let videoInHeading = names.contains { titleMatches($0) && !newChatNames.contains(labelKey($0)) }
            // 実機では新規チャットのボタンに現在マークが付かないので、キャンバスの見出しが対象動画名なら開いた動画とみなす。
            let videoInCanvas = elements.headings.contains { other in
                headingNames(other).contains { titleMatches($0) && !newChatNames.contains(labelKey($0)) }
            }
            return videos.count == 1 && (videoInHeading || videoInCanvas || videos.first.map { isCurrent($0.0) } == true)
        }
    }
    var current = initial
    var expectedChat = false
    guard let foundField: AXUIElement = waitFor(4, {
        guard inWindow(window) else { return nil }
        current = WindowElements(window)
        let fields = current.composers()
        fieldCount = fields.count
        expectedChat = isExpectedChat(in: current)
        guard expectedChat, fields.count == 1, let field = fields.first, enabled(field) else { return nil }
        return field
    }) else {
        let detail = current.diagnostic("宛先の見出しと入力欄", matches: fieldCount,
                                        scanned: "入力欄 \(current.fields.count) 件、宛先一致 \(expectedChat ? "あり" : "なし")",
                                        omitting: request.body)
        throw RelayError("宛先の見出しと入力欄を確認できません。 \(detail)",
                         code: request.exact == true ? 3 : 1)
    }
    // 新規チャットを開いた直後は入力欄が作り直されることがあるため、少し待って取り直す。
    usleep(1_000_000)
    guard let field: AXUIElement = waitFor(2, {
        guard inWindow(window) else { return nil }
        let fields = WindowElements(window).composers()
        guard fields.count == 1, let latest = fields.first, enabled(latest) else { return nil }
        return latest
    }) else {
        throw RelayError("入力欄を取り直せません。入力欄を確認してください。")
    }
    _ = foundField
    let draftChat = request.mode == "current" ? target
        : request.mode == "new" ? "\(target)の新規チャット" : target
    // Webのテキスト欄では改行コードがLFに揃う。
    let body = request.body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    var routeChanged = false
    func sameComposer(in screen: WindowElements) -> Bool {
        let fields = screen.composers()
        return fields.count == 1 && fields.first.map { CFEqual($0, field) && enabled($0) } == true
    }
    try setBody(body, in: field) {
        let screen = WindowElements(window)
        guard isExpectedChat(in: screen), sameComposer(in: screen), inWindow(window) else {
            throw RelayError("本文を入力する直前に宛先か入力欄が変わりました。",
                             code: RelayError.inputTargetChangedCode)
        }
        try requireEmpty(field, chat: draftChat, hasSubmit: screen.submitButtons().contains(where: enabled))
    }
    var buttonCount = 0
    var enabledCount = 0
    var inputMatches = false
    var observedLength: Int?
    func bodyMatches() -> Bool {
        let value: String? = attribute(field, kAXValueAttribute)
        observedLength = value?.utf16.count
        return value?.utf8.elementsEqual(body.utf8) == true
    }
    guard let button: AXUIElement = waitFor(2.5, {
        guard inWindow(window) else { return nil }
        current = WindowElements(window)
        let candidates = current.submitButtons()
        let buttons = candidates.filter(enabled)
        buttonCount = candidates.count
        enabledCount = buttons.count
        inputMatches = sameComposer(in: current)
        expectedChat = isExpectedChat(in: current)
        guard expectedChat, inputMatches, bodyMatches(), enabledCount == 1 else { return nil }
        return buttons.first
    }) else {
        let detail = current.diagnostic("Send / Queue ボタン", matches: buttonCount,
                                        scanned: "ボタン \(current.buttons.count) 件、操作可能 \(enabledCount) 件、宛先一致 \(expectedChat ? "あり" : "なし")、入力欄一致 \(inputMatches ? "あり" : "なし")",
                                        omitting: body)
        let length = observedLength.map(String.init) ?? "取得できず"
        throw RelayError("本文の一致または Send / Queue の有効化を確認できません。入力欄を確認してください。（UTF-16 入力欄 \(length) / 本文 \(body.utf16.count)） \(detail)",
                         code: request.exact == true && !expectedChat ? 3 : 1)
    }

    let before = visibleCopies(of: body, in: current.all)
    var refusal: String?
    func readyToPress() -> Bool {
        if let reason = beforeSend?() {
            refusal = reason
            return false
        }
        let screen = WindowElements(window)
        routeChanged = !isExpectedChat(in: screen) || !inWindow(window)
        let buttons = screen.submitButtons().filter(enabled)
        return !routeChanged && sameComposer(in: screen) && bodyMatches() &&
            buttons.count == 1 && buttons.first.map { CFEqual($0, button) } == true
    }
    let pressed = press(button, stillValid: readyToPress)
    if let refusal { throw RelayError(refusal, code: 3) }
    if routeChanged {
        throw RelayError("送信直前に画面の宛先が変わりました。入力欄を確認してください。", code: 3)
    }
    guard pressed == .success || pressed == .cannotComplete else {
        let detail = current.diagnostic("Send / Queue ボタン", matches: buttonCount,
                                        scanned: "ボタン \(current.buttons.count) 件、操作可能 \(enabledCount) 件",
                                        omitting: body)
        throw RelayError("送信ボタンを押せませんでした（AX \(pressed.rawValue)）。入力欄を確認してください。 \(detail)")
    }
    let confirmed = before.flatMap { count in
        waitFor(1.5) {
            guard let after = visibleCopies(of: body, in: descendants(window)), after > count else { return nil as Bool? }
            return true
        }
    } == true
    if pressed != .success && !confirmed {
        report("送信ボタンから応答を確認できませんでした。画面を確認してください。")
    }
    return ["status": "sent", "target": target, "arrival": confirmed ? "confirmed" : "unknown"]
}

#if REMOCN_RELAY
exit(nativeMain(Array(CommandLine.arguments.dropFirst())))
#else
do {
    let request = try JSONDecoder().decode(Request.self, from: FileHandle.standardInput.readDataToEndOfFile())
    let result = try run(request)
    let data = try JSONEncoder().encode(result)
    print(String(decoding: data, as: UTF8.self))
} catch let error as RelayError {
    if accessibilityDisabled || !AXIsProcessTrusted() {
        fputs("実行元（\(executionOrigin())）にアクセシビリティ権限がないか、サンドボックスで画面操作が制限されています。\n", stderr)
        exit(1)
    }
    fputs(error.message + "\n", stderr)
    exit(error.code)
} catch {
    fputs("画面操作の結果を取得できません: \(error)\n", stderr)
    exit(1)
}
#endif
