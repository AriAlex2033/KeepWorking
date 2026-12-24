import AppKit
import SwiftUI

private enum PromptCatalog {
    static let categories = ["持续执行", "任务拆分", "失败重试", "协同工作", "编程排错", "创作"]
    static let icons = ["play.circle", "list.bullet.indent", "arrow.clockwise", "person.2",
                        "chevron.left.forwardslash.chevron.right", "pencil.tip"]
    static let fields = ["任务目标", "验收标准", "权限边界", "停止条件"]
    static let rows: [(title: String, directive: String)] = [
        // The row index identifies saved favorites and recent prompts. Keep five per group.
        ("从目标到交付", "先核对现有成果，列出还差的步骤，然后直接执行。每完成一步就验证结果，直到通过验收或触发停止条件。"),
        ("从中断处继续", "检查上次的记录和实际产物，找出最后一个已验证的步骤。从下一步继续，避免重复提交或覆盖新改动。"),
        ("分批处理", "先用少量样本验证处理规则，再分批执行。每批记录成功、跳过和失败的项目，最后核对总数。"),
        ("跟进长任务", "启动前确认任务没有在运行。按合理间隔检查进度，遇到停滞先查看日志。到达时限就报告状态和恢复方法。"),
        ("交付前质量检查", "逐条核对验收标准，给出通过、未通过或未验证的依据。修复范围内的问题，复测受影响的部分。"),

        ("划分里程碑", "从交付日期倒推里程碑，写清每阶段的产物、依赖和完成标志。标出最可能拖延进度的一步，优先验证。"),
        ("找出关键路径", "列出各步骤的前置条件和耗时估计，标明假设。找出决定总工期的依赖链，列出现在能并行开始的工作。"),
        ("确定首版范围", "围绕一个核心使用场景，区分首版必需和可延后的功能。给出最短可用流程、验收示例和明确排除的事项。"),
        ("拆解调研问题", "把决策拆成可查证的问题，为每个问题列出所需证据和首选来源。先调查最可能改变结论的问题，标出证据缺口。"),
        ("把需求写成测试", "把每条需求改写为前提、操作和预期结果。覆盖正常流程、边界值和失败分支，并列出无法判定的需求。"),

        ("诊断后重试", "保留首次错误和输入，区分临时故障与固定限制。仅在可安全重复时重试，最多两次。记录每次改变和结果。"),
        ("处理服务限流", "遇到限流时遵守服务给出的等待时间，降低并发量。只重试未成功的请求，在时限内最多重试三次。"),
        ("恢复部分失败的批次", "用记录核对实际输出，区分成功、失败和状态不明的项目。先查清未知状态，再只补跑确认失败的项目。"),
        ("比较备用方案", "说明原方案卡在哪里，提出两种可行替代方案。用同一小样比较质量、时间和成本，推荐一种并说明取舍。"),
        ("准备恢复方案", "确定最近一次可用状态和此后的用户改动。先列出恢复步骤、风险和核验方法，未经确认不要回滚或覆盖数据。"),

        ("多智能体分工", "按独立交付物分配任务，明确各智能体能修改的文件、输入和输出。指定一人整合，避免同时修改同一区域。"),
        ("独立复核", "让复核者依据原始材料独立作答，再与初稿对照。逐项核实分歧，注明采纳哪一方的证据和仍有的疑点。"),
        ("约定协作接口", "在并行开发前约定输入、输出和错误处理。各给一个成功与失败示例，说明由谁验证两端能正确配合。"),
        ("整理交接说明", "为接手者列出目标、已验证的成果、文件位置和待办事项。附上复现步骤、已知风险和下一步具体操作。"),
        ("合并多方成果", "按共同要求比对各方成果，合并重复内容。依据原始证据解决冲突，把无法判断的部分单独列出供决策。"),

        ("最小化复现", "记录环境、输入、期望和实际表现。逐步去掉无关因素，直到找到能稳定触发问题的最小示例。"),
        ("定位回归", "比较最近正常版本与出错版本，用同一测试缩小引入问题的改动范围。在隔离环境验证原因，保留当前工作。"),
        ("修复并补测", "先写一个能重现缺陷的失败测试，再做最小修复。重跑该测试和相关测试，说明还未覆盖的情况。"),
        ("排查性能瓶颈", "固定输入和运行环境，多次测量基线。定位耗时最多的环节，每次只改变一个因素，比较前后耗时和结果正确性。"),
        ("审查代码改动", "按严重程度列出会影响正确性、数据完整性或兼容性的问题。给出文件位置、触发条件和验证方法，区分事实与推测。"),

        ("拟定创作方向", "根据受众和传播目标提出三个不同的切入点。每个方向写一句开场、一个核心画面和一个结尾，推荐最合适的一版。"),
        ("撰写短视频脚本", "按目标时长编排分镜，逐镜写出时长、画面、旁白和字幕。核对总时长，并为首镜提供两个不同的开场。"),
        ("把调研写成文章", "围绕读者最关心的问题组织材料。用具体例子解释结论，为关键事实注明来源和日期，标出尚未查证的说法。"),
        ("保留原声润色", "保留原文语气、事实、数字和引语，删去重复，理顺段落。给出完整修订稿，并说明三处最重要的修改。"),
        ("改编多平台文案", "用同一组已核实的事实写一封邮件、一条社交帖和一段页面简介。分别调整篇幅、语气和行动建议，保持承诺一致。"),
    ]

    static func group(_ prompt: UserPrompt) -> Int? {
        guard prompt.id.hasPrefix("kw.builtin."), let n = Int(prompt.id.dropFirst(11)),
              (1...rows.count).contains(n) else { return nil }
        return (n - 1) / 5
    }

    static func localized(_ language: Int) -> [UserPrompt] {
        let footer = Language.value("只在授权范围内操作。完成后列出结果、验证依据和未解决的问题。", language)
        return rows.enumerated().map { index, item in
            UserPrompt(id: "kw.builtin.\(index+1)", title: Language.value(item.title, language),
                       body: Language.value(item.directive, language) + "\n\n" + footer)
        }
    }
}

extension Workspace {
    var promptLanguage: Int { options.output == 0 ? options.language : options.output }

    var promptList: [UserPrompt] {
        PromptCatalog.localized(promptLanguage) + options.custom
    }

    @discardableResult
    func copyPrompt(_ prompt: UserPrompt, to board: NSPasteboard = .general) -> Bool {
        board.clearContents()
        guard board.setString(prompt.body, forType: .string) else {
            alert = tr("复制失败")
            return false
        }
        options.recents = Array(([prompt.id] + options.recents.filter { $0 != prompt.id }).prefix(30))
        return true
    }
}

struct PromptPage: View {
    @EnvironmentObject var w: Workspace
    @Environment(\.colorScheme) private var scheme
    @Environment(\.interfaceMotion) private var motion
    @State private var filter = 0
    @State private var group = -1
    @State private var query = ""
    @State private var selection = ""
    @State private var fields = [String](repeating: "", count: 4)
    @State private var edited: UserPrompt?
    @State private var deletion: UserPrompt?
    @State private var copiedID = ""
    @State private var receipt = 0

    private var accent: Color { scheme == .dark ? .mint : Color(kw: 0x007d68) }
    private static let tabs = ["全部", "收藏", "最近", "我的"]
    private var filtered: [UserPrompt] {
        let all = w.promptList
        var result: [UserPrompt]
        switch filter {
        case 1: result = all.filter { w.options.favorites.contains($0.id) }
        case 2: result = w.options.recents.compactMap { key in all.first { $0.id == key } }
        case 3: result = w.options.custom
        default: result = all
        }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.filter { item in
            guard group == -1 || PromptCatalog.group(item) == group else { return false }
            if needle.isEmpty || item.title.localizedCaseInsensitiveContains(needle) ||
                item.body.localizedCaseInsensitiveContains(needle) { return true }
            guard let n = PromptCatalog.group(item) else { return false }
            return tr(PromptCatalog.categories[n]).localizedCaseInsensitiveContains(needle)
        }
    }

    var body: some View {
        let items = filtered
        let current = items.first { $0.id == selection } ?? items.first
        return VStack(spacing: 13) {
            toolbar
            HStack(alignment: .top, spacing: 15) {
                library(items, current: current)
                    .frame(minWidth: 210, idealWidth: 255, maxWidth: 295)
                    .surface()
                if let current {
                    details(current).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .surface()
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "text.bubble").font(.largeTitle).foregroundColor(accent)
                        Text(tr("这里还没有提示词")).font(.headline)
                        Button(tr("显示全部"), action: clearFilter)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .surface()
                }
            }
            Label(tr("只复制到剪贴板，不会读取对话或自动发送。"), systemImage: "lock")
                .font(.footnote).foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.bottom, 20)
        .sheet(item: $edited) { item in
            PromptForm(original: item) { saved in
                var all = w.options.custom
                if let i = all.firstIndex(where: { $0.id == saved.id }) { all[i] = saved }
                else { all.append(saved) }
                w.options.custom = all
                clearFilter()
                filter = 3
                selection = saved.id
                fields = Array(repeating: "", count: 4)
            }
        }
        .alert(tr("删除提示词"), isPresented: Binding(get: { deletion != nil },
                                                 set: { if !$0 { deletion = nil } }),
               presenting: deletion) { item in
            Button(tr("取消"), role: .cancel) { }
            Button(tr("删除"), role: .destructive) {
                w.options.custom.removeAll { $0.id == item.id }
                w.options.favorites.removeAll { $0 == item.id }
                w.options.recents.removeAll { $0 == item.id }
            }
        } message: { item in Text(item.title) }
    }

    private func clearFilter() {
        query = ""
        group = -1
        filter = 0
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                TextField(tr("搜索提示词"), text: $query).textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundColor(.secondary)
                        .accessibilityLabel(tr("清空"))
                }
            }
            .padding(.horizontal, 12).frame(minWidth: 115, maxWidth: 295, minHeight: 33)
            .background(Color.secondary.opacity(0.10), in: Capsule())
            Spacer(minLength: 0)
            Picker(tr("输出语言"), selection: $w.options.output) {
                Text(tr("跟随界面")).tag(0)
                ForEach(Language.names.indices, id: \.self) { i in
                    Text(Language.names[i]).tag(i + 1)
                }
            }.fixedSize()
            Button { edited = UserPrompt() } label: {
                Label(tr("新建"), systemImage: "plus")
            }
            .disabled(w.options.custom.count >= 500).controlSize(.large).buttonStyle(.borderedProminent)
        }
    }

    private func library(_ items: [UserPrompt], current: UserPrompt?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("", selection: $filter) {
                ForEach(Self.tabs.indices, id: \.self) { i in Text(tr(Self.tabs[i])).tag(i) }
            }.labelsHidden().pickerStyle(.segmented)
                .onChange(of: filter) { _ in group = -1 }
            HStack {
                Menu {
                    Button(tr("全部分类")) { group = -1 }
                    ForEach(PromptCatalog.categories.indices, id: \.self) { i in
                        Button(tr(PromptCatalog.categories[i])) { group = i }
                    }
                } label: { Text(group == -1 ? tr("全部分类") : tr(PromptCatalog.categories[group])) }
                .menuStyle(.borderlessButton)
                .disabled(filter == 3)
                Spacer()
                Text("\(items.count)").monospacedDigit().font(.callout).foregroundColor(.secondary)
            }
            Divider()
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(items) { item in
                        let active = current?.id == item.id
                        let category = PromptCatalog.group(item)
                        HStack(spacing: 4) {
                            Button { selection = item.id } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: category.map { PromptCatalog.icons[$0] } ?? "doc.text")
                                        .frame(width: 17)
                                    Text(item.title).fontWeight(active ? .semibold : .regular)
                                        .lineLimit(2).multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                }
                                .foregroundColor(active ? accent : .primary)
                                .frame(minHeight: 40).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            favorite(item)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 2)
                        .background(active ? accent.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 11))
                        .animation(motion ? InteractionMotion.tint:nil,value:active)
                    }
                }
            }
        }
        .padding(13)
    }

    private func favorite(_ item: UserPrompt) -> some View {
        let marked = w.options.favorites.contains(item.id)
        return Button {
            if marked { w.options.favorites.removeAll { $0 == item.id } }
            else { w.options.favorites.append(item.id) }
        } label: {
            Image(systemName: marked ? "star.fill" : "star")
                .foregroundColor(marked ? .orange : .secondary)
                .frame(width: 20, height: 25)
                .activationBounce(marked)
                .animation(motion ? InteractionMotion.touch:nil,value:marked)
        }
        .buttonStyle(PressFeedback(scale:0.86))
        .help(marked ? tr("取消收藏") : tr("收藏"))
        .accessibilityLabel(marked ? tr("取消收藏") : tr("收藏"))
    }

    private func assembled(_ item: UserPrompt) -> UserPrompt {
        var copy = item
        let extras = fields.enumerated().compactMap { i, value -> String? in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return Language.value(PromptCatalog.fields[i], w.promptLanguage) + " — " + trimmed
        }
        if !extras.isEmpty { copy.body = extras.joined(separator: "\n") + "\n\n" + item.body }
        return copy
    }

    private func details(_ item: UserPrompt) -> some View {
        let prepared = assembled(item)
        let custom = PromptCatalog.group(item) == nil
        let copied = copiedID == prepared.id
        return VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                Text(item.title).font(.system(size: 18, weight: .bold))
                    .lineLimit(2).help(item.title)
                Spacer()
                favorite(item)
                Menu {
                    if custom { Button(tr("编辑")) { edited = item } }
                    Button(tr("另存为我的模板")) {
                        edited = UserPrompt(title: item.title, body: item.body)
                    }.disabled(w.options.custom.count >= 500)
                    if custom {
                        Divider()
                        Button(tr("删除"), role: .destructive) { deletion = item }
                    }
                } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(tr("管理模板"))
            }
            HStack {
                Text(tr("补充任务信息")).font(.headline)
                Spacer()
                Button(tr("清空")) { fields = Array(repeating: "", count: 4) }
                    .buttonStyle(.plain).foregroundColor(accent)
                    .disabled(fields.allSatisfy(\.isEmpty))
            }
            VStack(alignment: .leading, spacing: 9) {
                ForEach(PromptCatalog.fields.indices, id: \.self) { i in
                    TextField(tr(PromptCatalog.fields[i]), text: $fields[i], axis: .vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(1...2)
                        .controlSize(.large).accessibilityLabel(tr(PromptCatalog.fields[i]))
                }
            }
            Divider()
            Text(tr("复制预览")).font(.headline)
            ScrollView {
                Text(verbatim: prepared.body)
                    .font(.system(size: 14)).lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(13)
            }
            .frame(minHeight: 72, maxHeight: .infinity)
            .background(accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 13))
            .id(item.id)
            HStack {
                Text(custom ? tr("自建模板保留原文") : Language.names[Language.resolve(w.promptLanguage)])
                    .font(.caption).foregroundColor(.secondary).lineLimit(2)
                Spacer()
                Button {
                    guard w.copyPrompt(prepared) else { return }
                    receipt += 1
                    let ticket = receipt
                    copiedID = prepared.id
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                        if receipt == ticket { copiedID = "" }
                    }
                } label: {
                    Label {
                        Text(copied ? tr("已复制") : tr("复制提示词")).contentTransition(.opacity)
                    } icon: {
                        Image(systemName:copied ? "checkmark":"doc.on.doc").activationBounce(copied)
                    }.animation(motion ? InteractionMotion.touch:nil,value:copied)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
            }
        }
        .padding(19)
        .onChange(of: prepared.body) { _ in copiedID = "" }
    }
}

private struct PromptForm: View {
    @Environment(\.dismiss) private var dismiss
    @State private var value: UserPrompt
    var save: (UserPrompt) -> Void

    init(original: UserPrompt, save: @escaping (UserPrompt) -> Void) {
        _value = State(initialValue: original)
        self.save = save
    }

    private var trimmed: UserPrompt {
        UserPrompt(id: value.id, title: value.title.trimmingCharacters(in: .whitespacesAndNewlines),
                   body: value.body.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr("我的提示词")).font(.title2.bold())
            TextField(tr("模板名称"), text: $value.title).textFieldStyle(.roundedBorder).controlSize(.large)
            TextEditor(text: $value.body).font(.body)
                .padding(8).frame(height: 248)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.18)))
                .accessibilityLabel(tr("提示词"))
            HStack {
                Text("\(value.title.count)/128    ·    \(value.body.count)/24000")
                    .monospacedDigit().foregroundColor(.secondary)
                Spacer()
                Button(tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(tr("保存")) { save(trimmed); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.title.isEmpty || trimmed.body.isEmpty ||
                                value.title.count > 128 || value.body.count > 24_000)
            }
        }.padding(22).frame(width: 530)
    }
}
