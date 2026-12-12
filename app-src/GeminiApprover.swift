import SwiftUI
import Cocoa
import Combine

private let iris = Color(red: 0.32, green: 0.36, blue: 0.87)

private extension View {
    func surface() -> some View {
        background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.primary.opacity(0.09), lineWidth: 1))
    }
}

private struct ActionStyle: ButtonStyle {
    var hero = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 16).frame(minHeight: 34)
            .foregroundColor(hero ? Color(red: 0.16, green: 0.18, blue: 0.41) : .white)
            .background(hero ? Color.white : iris, in: Capsule())
            .opacity(!enabled ? 0.5 : configuration.isPressed ? 0.7 : 1)
    }
}

private struct StatusLine: View {
    let text: String
    let color: Color
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(text).font(.system(size: 12, weight: .medium))
        }
    }
}

private extension AppState {
    var phaseColor: Color {
        if !trusted || [.limited, .unconfirmed, .waitingForApp, .waitingForWindow].contains(phase) { return .orange }
        return running ? (previewOnly ? .cyan : .green) : .secondary
    }
    var relayColor: Color {
        if relay.error != nil || pendingReview != nil || relay.phase == .waitingForLock { return .orange }
        return relay.phase == .listening ? .green : relay.runningIDs.isEmpty ? .secondary : .blue
    }
    var actionSymbol: String { !trusted ? "lock.open" : running ? "pause.fill" : previewOnly ? "eye" : "play.fill" }
}

@MainActor
struct ContentView: View {
    @ObservedObject var state: AppState
    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().frame(width: 38, height: 38).accessibilityHidden(true)
                Text("GeminiApprover").font(.system(size: 19, weight: .bold, design: .rounded))
                Spacer()
                Button { state.stopAll() } label: {
                    Label("全部停止", systemImage: "stop.circle")
                }
                .disabled(!state.hasActivity || state.closing)
                .keyboardShortcut(".", modifiers: [.command, .shift])
                .help("暂停审批并停止接收新命令。有运行中的任务时可选择中断。")
                Button { state.sheet = .preferences } label: {
                    Label("设置", systemImage: "gearshape").labelStyle(.iconOnly)
                }.help("设置")
            }
            ApprovalCard(state: state)
            RelayCard(state: state)
            ActivityView(state: state)
        }
        .padding(.horizontal, 20).padding(.bottom, 20).padding(.top, 4)
        .frame(minWidth: 530, idealWidth: 610, minHeight: 585, idealHeight: 650)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .bottom) {
            if let message = state.notice, state.sheet == nil {
                Text(message).padding(10).background(.regularMaterial, in: Capsule()).padding(.bottom, 24)
            }
        }
        .sheet(item: $state.sheet) { sheet in DetailsSheet(state: state, page: sheet) }
    }
}

@MainActor
private struct ApprovalCard: View {
    @ObservedObject var state: AppState
    private var hint: String {
        switch state.phase {
        case .waitingForWindow where state.lastScan != nil: return "请在Gemini中打开一个对话，监视将自动继续。"
        case .waitingForApp: return "Gemini启动后会自动继续。"
        case .monitoring:
            return state.autoSwitchBackground ? "当前对话和后台对话 · 输入时暂缓切换" : "检测到当前对话中的“允许”时自动点击。"
        default: return state.approvalDetail
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 7) {
                Image(systemName: "cursorarrow.click").accessibilityHidden(true)
                Text("自动审批").fontWeight(.semibold)
                Text(state.scope).font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 8).padding(.vertical, 4).background(.white.opacity(0.16), in: Capsule())
                Spacer()
                Text("本次点击").foregroundColor(.white.opacity(0.85))
                Text("\(state.clickCount)").monospacedDigit().font(.system(size: 17, weight: .bold, design: .rounded))
                if state.clickCount > 0 {
                    Button { state.clickCount = 0 } label: { Label("重置点击次数", systemImage: "arrow.counterclockwise").labelStyle(.iconOnly) }
                        .buttonStyle(.plain).help("重置点击次数")
                }
            }.font(.system(size: 13))
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 9) {
                        Circle().fill(state.running || !state.trusted || state.phase == .limited ? state.phaseColor : .white.opacity(0.8))
                            .frame(width: 9, height: 9).padding(4).background(.white.opacity(0.13), in: Circle())
                            .accessibilityHidden(true)
                        Text(state.approvalTitle).font(.system(size: 25, weight: .bold))
                    }
                    Text(hint).font(.system(size: 13)).foregroundColor(.white.opacity(0.88))
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                Spacer(minLength: 0)
                Button(action: state.toggleApproval) {
                    Label(state.actionTitle, systemImage: state.actionSymbol)
                }.buttonStyle(ActionStyle(hero: true)).fixedSize().disabled(state.closing)
            }
            Divider().overlay(.white.opacity(0.16))
            HStack(spacing: 12) {
                if state.trusted {
                    if state.running {
                        if let date = state.lastScan {
                            Label("检查于\(date.formatted(date: .omitted, time: .standard))", systemImage: "clock")
                                .monospacedDigit()
                        } else { Text("正在连接…") }
                        if state.powerOn { Label("屏幕保持唤醒", systemImage: "sun.max") }
                        if state.powerFailed { Text("保持唤醒失败") }
                    } else {
                        Button { state.previewOnly.toggle() } label: {
                            Label(state.previewOnly ? "切换为自动审批" : "只预览匹配结果", systemImage: state.previewOnly ? "cursorarrow.click" : "eye")
                        }
                    }
                } else {
                    Button(action: state.refreshPermission) { Label("重新检查", systemImage: "arrow.clockwise") }
                }
                Spacer()
                if state.phase == .waitingForApp || state.phase == .waitingForWindow {
                    Button("打开Gemini") {
                        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.GeminiMacOS") {
                            NSWorkspace.shared.open(url)
                        } else { state.showNotice("未找到Gemini.app") }
                    }
                } else {
                    Button { state.sheet = .preferences } label: { Label("审批设置", systemImage: "slider.horizontal.3") }
                }
            }.font(.system(size: 12, weight: .medium)).buttonStyle(.plain).frame(minHeight: 17)
        }
        .foregroundColor(.white)
        .padding(.horizontal, 22).padding(.vertical, 18)
        .background {
            ZStack {
                LinearGradient(colors: [Color(red: 0.105, green: 0.125, blue: 0.25),
                                        Color(red: 0.21, green: 0.23, blue: 0.49)],
                               startPoint: .leading, endPoint: .trailing)
                RadialGradient(colors: [state.running ? Color.teal.opacity(0.68) : Color.indigo.opacity(0.85), .clear],
                               center: .topTrailing, startRadius: 0, endRadius: 290)
                ForEach(0..<4) { step in
                    Circle().stroke(.white.opacity(0.085), lineWidth: 1)
                        .frame(width: 245 + CGFloat(step * 54), height: 245 + CGFloat(step * 54))
                        .offset(x: 236, y: -109)
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

@MainActor
private struct RelayCard: View {
    @ObservedObject var state: AppState
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "terminal").font(.system(size: 18, weight: .medium))
                    .frame(width: 40, height: 40).foregroundColor(.indigo)
                    .background(Color.indigo.opacity(0.11), in: RoundedRectangle(cornerRadius: 11)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 10) {
                        Text("本机命令中继").font(.system(size: 15, weight: .semibold))
                        StatusLine(text: state.relayTitle, color: state.relayColor)
                    }
                    Text(state.relay.error ?? (state.relayRequested || !state.relay.runningIDs.isEmpty ||
                         state.pendingReview != nil || !state.relay.queuedIDs.isEmpty || state.relay.pendingCount > 0
                         ? state.taskSummary : "允许通过本地文件提交命令，独立于自动审批。"))
                        .font(.system(size: 12)).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 2)
                Button(state.relayRequested ? "停止接收" : state.pendingReview == nil ? "开启中继…" : "检查队列…") {
                    if state.relayRequested { state.stopRelay() } else { state.inspect() }
                }.fixedSize().disabled(state.closing || state.inspecting)
            }
            HStack(spacing: 18) {
                Button { state.bridge.refresh(); state.sheet = .tasks } label: {
                    Label("查看任务", systemImage: "list.bullet.rectangle")
                }
                Button { state.sheet = .guide } label: { Label("查看协议", systemImage: "doc.text") }
                Spacer()
                if !state.relay.runningIDs.isEmpty && !state.relayRequested {
                    Button("中断任务…") { state.sheet = .tasks }.foregroundColor(.red)
                } else {
                    Button(action: state.copyGuide) { Label("复制协议", systemImage: "doc.on.doc") }
                }
            }.font(.system(size: 12, weight: .medium)).buttonStyle(.plain).foregroundColor(.primary.opacity(0.78))
        }.padding(18).surface()
    }
}

private extension LogKind {
    var caption: String {
        switch self {
        case .foreground: return "当前"
        case .background: return "后台"
        case .bridge: return "中继"
        case .preview: return "预览"
        case .system: return "系统"
        case .warning: return "警告"
        }
    }
    var color: Color {
        switch self {
        case .foreground: return .primary
        case .background: return .blue
        case .bridge: return .indigo
        case .warning: return .orange
        case .preview, .system: return .secondary
        }
    }
}

@MainActor
private struct ActivityView: View {
    @ObservedObject var state: AppState
    @State private var filter = "全部"
    private var entries: [LogEntry] {
        state.logEntries.filter { entry in
            filter == "全部" || entry.kind.caption == filter ||
            (filter == "审批" && [.foreground, .background, .preview].contains(entry.kind))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("最近活动").font(.system(size: 15, weight: .semibold))
                Spacer()
                Picker("筛选活动", selection: $filter) {
                    ForEach(["全部", "审批", "中继", "警告"], id: \.self) { Text($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 212).controlSize(.small)
                Menu {
                    Button("打开日志文件", action: state.openLog)
                    Button("清空列表（保留文件）", action: state.clearList).disabled(state.logEntries.isEmpty)
                } label: {
                    Label("日志操作", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("日志操作")
            }.padding(.horizontal, 18).padding(.vertical, 14)
            Divider()
            if entries.isEmpty {
                VStack(spacing: 7) {
                    Image(systemName: "waveform.path.ecg").font(.system(size: 25)).foregroundColor(.indigo).accessibilityHidden(true)
                    Text(filter == "全部" ? "暂无活动" : "暂无\(filter)记录").font(.system(size: 14, weight: .medium))
                    Text("这里显示本次运行的最近200条记录，清空列表会保留日志文件。")
                        .font(.system(size: 12)).foregroundColor(.secondary).multilineTextAlignment(.center)
                }.padding(14).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(entries) { entry in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(entry.date.formatted(date: .omitted, time: .standard)).monospacedDigit().foregroundColor(.secondary)
                                Text(entry.kind.caption).fontWeight(.medium).foregroundColor(entry.kind.color)
                                Text(entry.message).textSelection(.enabled)
                                Spacer(minLength: 0)
                            }
                            .font(.system(size: 12)).padding(.vertical, 8)
                            .accessibilityElement(children: .combine)
                            Divider()
                        }
                    }.padding(.horizontal, 16)
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).surface()
    }
}

@MainActor
struct DetailsSheet: View {
    @ObservedObject var state: AppState
    let page: AppSheet
    @State private var selectedIDs = Set<String>()
    @State private var automatic = false
    @State private var confirmClear = false
    @State private var confirmInterrupt = false
    @State private var interruptIDs = Set<String>()
    @State private var expandedRequest: String?
    @State private var requestDescription: String?

    private var title: String {
        switch page {
        case .preferences: return "设置"
        case .startBridge: return "开启本机命令中继"
        case .tasks: return "中继任务"
        case .guide: return "命令中继协议"
        }
    }

    private func close() {
        if page == .startBridge { state.cancelReview() }
        state.sheet = nil
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text(title).font(.system(size: 20, weight: .bold))
                Spacer()
                if page == .preferences { Text(appVersionString()).foregroundColor(.secondary) }
                if page == .tasks {
                    Button { state.bridge.refresh() } label: { Label("刷新", systemImage: "arrow.clockwise") }
                }
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: page == .preferences ? 10 : 12) {
                    switch page {
                    case .preferences: preferences
                    case .startBridge: activation
                    case .tasks: tasks
                    case .guide:
                        protocolPreview
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(3)
            }
            Divider()
            HStack {
                if let notice = state.notice { Text(notice).font(.caption).foregroundColor(.secondary) }
                Spacer()
                Button(page == .startBridge ? "取消" :
                       page == .tasks && !state.relayRequested && !state.relay.runningIDs.isEmpty ? "等待完成" : "完成",
                       action: close).keyboardShortcut(.cancelAction)
                if page == .startBridge {
                    Button(selectedIDs.isEmpty ? "只接收新命令" : "开启并处理所选\(selectedIDs.count)项") {
                        state.enableRelay(including: selectedIDs, onLaunch: automatic)
                    }.buttonStyle(ActionStyle()).disabled(state.pendingReview == nil || state.closing)
                } else if page == .guide {
                    Button("复制协议", action: state.copyGuide).buttonStyle(ActionStyle()).disabled(state.guide == nil)
                }
            }
        }
        .padding(22).frame(width: 500, height: 535)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { automatic = state.startAtLaunch; state.bridge.refresh() }
        .onDisappear {
            if page == .startBridge && !state.relayRequested { state.cancelReview() }
        }
    }

    private var protocolPreview: some View {
        let parts = (state.guide ?? "安装包缺少BRIDGE.md，请检查安装来源。").components(separatedBy: "\n\n")
        return ForEach(parts.indices, id: \.self) { i in
            let block = parts[i]
            if block.hasPrefix("## ") || block.hasPrefix("# ") {
                Text(String(block.drop(while: { $0 == "#" || $0 == " " }))).font(.headline)
            } else if block.hasPrefix("```") {
                Text(block.split(separator: "\n").dropFirst().dropLast().joined(separator: "\n"))
                    .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            } else {
                let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
                Text((try? AttributedString(markdown: block, options: options)) ?? AttributedString(block))
                    .textSelection(.enabled).font(.system(size: 13)).lineSpacing(3)
            }
        }
    }

    private func option(_ name: String, _ hint: String, _ binding: Binding<Bool>) -> some View {
        Toggle(isOn: binding) {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.system(size: 13, weight: .medium))
                Text(hint).font(.system(size: 12)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.toggleStyle(.switch).controlSize(.small).accessibilityLabel(name).accessibilityHint(hint)
    }

    @ViewBuilder private var preferences: some View {
        Text("自动审批").font(.headline)
        option("仅预览匹配结果", state.running ? "请先暂停，再更改审批模式。" : "检查当前窗口，不会点击或切换对话。", $state.previewOnly)
            .disabled(state.running)
        option("自动切换后台对话", "会短暂离开当前对话。检测到你正在操作Gemini时暂缓切换。", $state.autoSwitchBackground)
            .disabled(state.previewOnly)
        option("监视时保持屏幕唤醒", "暂停或退出后恢复系统休眠，手动锁屏仍然生效。", $state.preventDisplaySleep)
        Divider()
        Text("应用与数据").font(.headline)
        option("在Dock中显示图标", "隐藏后可从菜单栏重新打开主窗口。", $state.showInDock)
        option("随App启动接收命令", state.relayRequested ? "如有积压，先等你确认。停止接收时会关闭此选项。" : "需在开启中继时单独选择。", Binding(
            get: { state.startAtLaunch }, set: { state.setLaunchPreference($0) }
        )).disabled(!state.relayRequested && !state.startAtLaunch)
        Picker("本地历史保留期限", selection: $state.retentionDays) {
            Text("7天").tag(7)
            Text("30天").tag(30)
            Text("90天").tag(90)
            Text("永久").tag(0)
        }.fixedSize()
        HStack {
            Text(state.relay.historyBytes == 0 ? "暂无中继历史" :
                 "中继历史占用\(ByteCountFormatter.string(fromByteCount: state.relay.historyBytes, countStyle: .file))")
                .font(.caption).foregroundColor(.secondary)
            Spacer()
            Button("清理本地历史…") { confirmClear = true }
                .alert("清理日志与已完成的请求和结果？", isPresented: $confirmClear) {
                    Button("取消", role: .cancel) {}
                    Button("清理", role: .destructive, action: state.clearHistory)
                } message: { Text("此操作无法撤销。保留去重记录、排队、运行中和待投递的任务。") }
        }
        if let m = state.metrics {
            DisclosureGroup("本次运行的检查统计") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("上次检查用时\(m.lastCycleMilliseconds)毫秒，包含等待窗口更新的时间。")
                    Text("查看后台对话\(m.backgroundVisits)次，其中\(m.noMatchVisits)次没有找到审批按钮。")
                    Text("因检测到用户操作，暂缓后台切换\(m.inputDeferrals)轮。")
                }.font(.callout).foregroundColor(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private var activation: some View {
        Label("命令会以你的macOS账户运行", systemImage: "exclamationmark.shield.fill").font(.headline)
        Text("能写入收件箱的程序都可以提交命令，包括修改文件和访问网络。启用前请确认写入来源可信。暂停自动审批不会关闭中继。")
            .fixedSize(horizontal: false, vertical: true)
        Text(state.bridgeRoot.appendingPathComponent("inbox").path)
            .font(.system(size: 12, design: .monospaced)).textSelection(.enabled).foregroundColor(.secondary)
        if let queued = state.pendingReview {
            if queued.isEmpty {
                Label("收件箱没有积压任务", systemImage: "checkmark.circle").foregroundColor(.secondary)
            } else {
                Text("发现\(queued.count)个旧请求，请勾选要执行的任务").font(.headline)
                Text("点“查看命令”核对内容。未勾选的旧请求会归档到skipped/，不会执行。")
                    .foregroundColor(.secondary).font(.callout)
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(queued, id: \.self) { id in
                        HStack(alignment: .firstTextBaseline) {
                            Toggle(id, isOn: Binding(
                                get: { selectedIDs.contains(id) },
                                set: { if $0 { selectedIDs.insert(id) } else { selectedIDs.remove(id) } }
                            )).font(.system(.body, design: .monospaced))
                            Spacer()
                            Button(expandedRequest == id ? "收起" : "查看命令") {
                                if expandedRequest == id {
                                    expandedRequest = nil
                                    requestDescription = nil
                                    return
                                }
                                expandedRequest = id
                                requestDescription = nil
                                state.bridge.inspectRequest(id) { result in
                                    guard expandedRequest == id else { return }
                                    switch result {
                                    case .success(let text): requestDescription = text
                                    case .failure(let error):
                                        selectedIDs.remove(id)
                                        requestDescription = "无法预览 · \(error.localizedDescription)"
                                    }
                                }
                            }.controlSize(.small).fixedSize().accessibilityHint("核对任务\(id)的工作目录和命令")
                        }
                        if expandedRequest == id {
                            Text(requestDescription ?? "正在读取…")
                                .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                Button("查看收件箱") { NSWorkspace.shared.open(state.bridgeRoot.appendingPathComponent("inbox")) }
            }
        } else if state.inspecting { ProgressView("正在检查队列…").controlSize(.small) }
        else { Button("重新检查收件箱") { state.inspect() } }
        Divider()
        option("随App启动接收命令", "下次启动如有积压任务，会等待你确认。", $automatic)
    }

    private func idList(_ ids: [String]) -> some View {
        LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(ids, id: \.self) { id in Text(id).font(.system(.body, design: .monospaced)).textSelection(.enabled) }
        }
    }

    @ViewBuilder private var tasks: some View {
        StatusLine(text: state.relayTitle + " · " + state.taskSummary, color: state.relayColor)
        if let issue = state.relay.error { Text(issue).foregroundColor(.orange) }
        if let time = state.relay.lastChecked {
            Text("上次检查 \(time.formatted(date: .omitted, time: .standard))").font(.caption).foregroundColor(.secondary)
        }
        if !state.relay.runningIDs.isEmpty {
            Text("正在运行").font(.headline)
            ForEach(state.relay.runningIDs, id: \.self) { id in
                HStack {
                    Text(id).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    Spacer()
                    Button("中断…") {
                        interruptIDs = [id]
                        confirmInterrupt = true
                    }.controlSize(.small).fixedSize().accessibilityHint("仅中断任务\(id)")
                }
            }
            Text(state.relayRequested ? "中断某个任务后，中继仍会接收新命令。" : "已停止接收。关闭此窗口后，已领取的任务会继续运行至完成。")
                .foregroundColor(.secondary)
                .alert("中断所选的\(interruptIDs.count)项命令？", isPresented: $confirmInterrupt) {
                    Button("继续运行", role: .cancel) {}
                    Button("中断", role: .destructive) { state.bridge.interrupt(ids: interruptIDs) }
                } message: {
                    Text(interruptIDs.sorted().joined(separator: "\n") + "\n已经完成的操作无法撤回，请核对任务是否产生了部分结果。")
                }
            if state.relay.runningIDs.count > 1 && !state.relayRequested {
                Button("中断以上全部任务…") {
                    interruptIDs = Set(state.relay.runningIDs)
                    confirmInterrupt = true
                }
            }
        }
        if state.relayRequested { Button("停止接收新命令") { state.stopRelay() } }
        Divider()
        Text("收件箱").font(.headline)
        if state.relay.queuedIDs.isEmpty { Text("暂无排队任务").foregroundColor(.secondary) }
        else { idList(state.relay.queuedIDs) }
        if FileManager.default.fileExists(atPath: state.bridgeRoot.path) {
            Button("在访达中查看中继目录") { NSWorkspace.shared.open(state.bridgeRoot) }
        }
    }
}

@MainActor
struct MenuBarPopoverView: View {
    @ObservedObject var state: AppState
    let open: (AppSheet?) -> Void
    let quit: () -> Void
    let resize: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "checkmark.shield.fill").foregroundColor(.indigo)
                Text("GeminiApprover").font(.system(size: 15, weight: .bold, design: .rounded))
                Spacer()
                Button { open(.preferences) } label: {
                    Label("设置", systemImage: "gearshape").labelStyle(.iconOnly)
                }.buttonStyle(.plain).help("设置")
            }
            Divider()
            service("自动审批", status: state.approvalTitle, color: state.phaseColor,
                    info: state.phase == .limited || state.phase == .unconfirmed ? state.detail : "\(state.scope) · 本次点击\(state.clickCount)次",
                    action: state.actionTitle) {
                if state.trusted { state.toggleApproval() }
                else { open(nil); state.requestPermission() }
            }
            service("命令中继", status: state.relayTitle, color: state.relayColor,
                    info: state.relay.error ?? state.taskSummary, action: state.relayRequested ? "停止接收" : state.pendingReview != nil ? "检查队列…" : "开启中继…") {
                if state.relayRequested { state.stopRelay() } else { open(.startBridge) }
            }
            Divider()
            HStack {
                Button("查看任务") { open(.tasks) }
                Spacer()
                Button("全部停止") {
                    state.stopAll()
                    if !state.relay.runningIDs.isEmpty { open(.tasks) }
                }.disabled(!state.hasActivity)
            }
            HStack {
                Button { open(nil) } label: { Label("打开主窗口", systemImage: "macwindow") }
                Spacer()
                Button("退出", action: quit)
            }.buttonStyle(.plain).foregroundColor(.secondary)
        }
        .font(.system(size: 12)).padding(16).frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
        .onReceive(state.objectWillChange) { _ in resize() }
    }

    private func service(_ name: String, status: String, color: Color, info: String, action: String,
                         run: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.system(size: 12)).foregroundColor(.secondary)
            HStack {
                StatusLine(text: status, color: color)
                Spacer()
                Button(action, action: run).controlSize(.small).disabled(state.closing)
            }
            Text(info).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let state = AppState()
    private static let mainWindowOriginKey = "mainWindowOrigin"
    private var mainWindow: NSWindow?
    private var item: NSStatusItem!
    private var panel: MenuBarPanel!
    private var observer: AnyCancellable?
    private var permissionTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(state.showInDock ? .regular : .accessory)
        setupCommands()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.action = #selector(togglePanel)
        item.button?.target = self
        panel = MenuBarPanel(hosting: NSHostingController(rootView: MenuBarPopoverView(
            state: state,
            open: { [weak self] page in self?.show(page) },
            quit: { [weak self] in self?.panel.dismiss(); NSApp.terminate(nil) },
            resize: { [weak self] in DispatchQueue.main.async { self?.panel.reposition() } }
        )))
        observer = state.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.updateIcon() }
        updateIcon()
        state.launch()
    }

    private func makeMainWindow() -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: ContentView(state: state)))
        window.title = "GeminiApprover"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 530, height: 585)
        window.setContentSize(NSSize(width: 610, height: 650))
        window.setFrameAutosaveName("GeminiApprover.Console")
        window.delegate = self
        return window
    }

    private func setupCommands() {
        let bar = NSMenu()
        let main = NSMenu()
        bar.addItem(withTitle: "GeminiApprover", action: nil, keyEquivalent: "").submenu = main
        main.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: ",").target = self
        main.addItem(.separator())
        main.addItem(withTitle: "隐藏GeminiApprover", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        main.addItem(withTitle: "退出GeminiApprover", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "编辑")
        bar.addItem(withTitle: "编辑", action: nil, keyEquivalent: "").submenu = edit
        edit.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let windows = NSMenu(title: "窗口")
        bar.addItem(withTitle: "窗口", action: nil, keyEquivalent: "").submenu = windows
        windows.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windows.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.mainMenu = bar
        NSApp.windowsMenu = windows
    }

    private func updateIcon() {
        guard let button = item?.button else { return }
        let warning = state.relay.error != nil || state.pendingReview != nil ||
            (state.running && ![.monitoring, .preview].contains(state.phase))
        let symbol = warning ? "exclamationmark.shield" :
            state.running ? (state.previewOnly ? "eye" : "checkmark.shield.fill") :
            state.hasActivity ? "terminal.fill" : "shield"
        let text = "GeminiApprover · " + state.statusSummary
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: text)
        let config = NSImage.SymbolConfiguration(pointSize: 16, weight: .semibold, scale: .medium)
        let image = icon?.withSymbolConfiguration(config) ?? icon
        image?.isTemplate = true
        button.image = image
        button.toolTip = text
        button.setAccessibilityLabel(text)
        if !state.trusted && permissionTimer == nil {
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                DispatchQueue.main.async { self?.state.refreshPermission() }
            }
        } else if state.trusted {
            permissionTimer?.invalidate()
            permissionTimer = nil
        }
    }

    @objc private func togglePanel() {
        guard let button = item.button else { return }
        if panel.isVisible { panel.dismiss(); return }
        state.refreshPermission()
        state.bridge.refresh()
        panel.show(from: button, mouseLocation: NSApp.currentEvent?.type == .leftMouseUp ? NSEvent.mouseLocation : nil)
    }

    @objc private func showSettings() { show(.preferences) }

    private func show(_ page: AppSheet?) {
        let menuScreen = panel.isVisible ? panel.screen : nil
        panel.dismiss()
        state.refreshPermission()
        let existing = mainWindow
        let window = existing ?? makeMainWindow()
        mainWindow = window
        if !window.isVisible {
            let screens = NSScreen.screens
            let pointer = NSEvent.mouseLocation
            if let preferred = menuScreen ?? screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main {
                let saved = UserDefaults.standard.string(forKey: Self.mainWindowOriginKey).map(NSPointFromString)
                let origin = MainWindowPlacement.origin(
                    for: window.frame.size, savedOrigin: existing?.frame.origin ?? saved,
                    preferredScreen: preferred.visibleFrame, screens: screens.map(\.visibleFrame)
                )
                window.setFrameOrigin(origin)
            }
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        guard state.sheet == nil else { return }
        if page == .startBridge { state.inspect() } else { state.sheet = page }
    }

    func windowDidMove(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === mainWindow,
              window.isVisible, !window.isMiniaturized else { return }
        UserDefaults.standard.set(NSStringFromPoint(window.frame.origin), forKey: Self.mainWindowOriginKey)
    }

    func applicationDidBecomeActive(_ notification: Notification) { state.refreshPermission() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show(nil)
        return false
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if !UserDefaults.standard.bool(forKey: "explainedMenuBar") {
            let alert = NSAlert()
            alert.messageText = "关闭窗口后仍在菜单栏运行"
            alert.informativeText = "点击菜单栏图标可查看任务、停止自动化或退出应用。"
            alert.addButton(withTitle: "关闭窗口")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
            UserDefaults.standard.set(true, forKey: "explainedMenuBar")
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if state.closing { return .terminateLater }
        panel?.dismiss()
        var interrupt = false
        if !state.relay.runningIDs.isEmpty {
            let alert = NSAlert()
            alert.messageText = "仍有\(state.relay.runningIDs.count)项命令在运行"
            alert.informativeText = "退出会停止接收新命令。中断任务不能撤回已发生的操作。"
            alert.addButton(withTitle: "完成后退出")
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "中断并退出")
            switch alert.runModal() {
            case .alertFirstButtonReturn: break
            case .alertThirdButtonReturn: interrupt = true
            default: return .terminateCancel
            }
        }
        state.shutdown(interrupt: interrupt) { NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}

#if !APP_TESTING
@main
struct GeminiApproverLauncher {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
#endif
