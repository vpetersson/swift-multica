import MulticaKit
import SwiftUI

struct IssueDetailView: View {
    @Environment(WorkspaceSession.self) private var session
    @Environment(WorkspaceDirectory.self) private var directory
    @Environment(\.dismiss) private var dismiss
    @State private var store: IssueDetailStore?
    @State private var subIssues: SubIssuesStore?
    @State private var runs: IssueRunsStore?
    /// Whether the next comment joins the agents' running turns (the web's default).
    @State private var steerRuns = true
    @State private var draft = ""
    @State private var draftAttachments: [MulticaKit.Attachment] = []
    @State private var replyTo: TimelineEntry?
    @State private var editingDueDate = false
    @State private var editingStartDate = false
    @State private var editingLabels = false
    @State private var addingBlocker = false
    @State private var choosingParent = false
    @State private var confirmingDelete = false
    @State private var titleDraft = ""
    @State private var descriptionDraft: String?
    @State private var descriptionAttachmentIDs: [String] = []
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @State private var awayFromBottom = false
    @FocusState private var composerFocused: Bool
    @FocusState private var titleFocused: Bool

    let issueID: String
    var onChange: @MainActor (MulticaKit.Issue) -> Void = { _ in }

    var body: some View {
        Group {
            if let store {
                content(store)
            } else {
                ProgressView()
            }
        }
        .inlineNavigationTitle()
        .task {
            if store == nil {
                store = IssueDetailStore(api: session.api, issueID: issueID, currentUserID: session.user.id, onIssueChanged: onChange)
                subIssues = SubIssuesStore(api: session.api, parentID: issueID, onIssueChanged: onChange)
                runs = IssueRunsStore(api: session.api, issueID: issueID)
            }
            let detail = store
            let children = subIssues
            let issueRuns = runs
            await withTaskGroup(of: Void.self) { group in
                if let detail { group.addTask { await detail.refresh() } }
                if let children { group.addTask { await children.refresh() } }
                if let issueRuns { group.addTask { await issueRuns.refresh() } }
            }
        }
    }

    /// Guests read; everyone else edits, as on web.
    private var canEdit: Bool { directory.member(userID: session.user.id)?.role != .guest }

    @ViewBuilder
    private func content(_ store: IssueDetailStore) -> some View {
        LoadingContent(state: store.issue, retry: store.refresh) { issue in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header(issue, store: store)
                    if let runs {
                        AgentWorkingChip(runs: runs)
                    }
                    properties(issue, store: store)
                    if !store.issueReactions.isEmpty || canEdit {
                        ReactionsRow(groups: store.issueReactions, canReact: canEdit) { emoji in
                            Task { await store.toggleIssueReaction(emoji) }
                        }
                    }
                    descriptionSection(issue, store: store)
                    PropertiesSection(store: store, issue: issue, canEdit: canEdit)
                    if let subIssues {
                        SubIssuesSection(store: subIssues, canEdit: canEdit)
                    }
                    AttachmentsSection(store: store, canEdit: canEdit)
                    if canEdit || !issue.blockedBy.isEmpty || !issue.blocking.isEmpty {
                        relations(issue)
                    }
                    if let runs {
                        IssueRunsSection(store: runs)
                    }
                    Divider()
                    TimelineSection(store: store, replyTo: $replyTo, composerFocused: $composerFocused)
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollPosition($scrollPosition)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentSize.height - geometry.visibleRect.maxY
            } action: { _, distance in
                let away = Self.showsJumpToLatest(distance: distance, showing: awayFromBottom)
                if away != awayFromBottom { withAnimation(.snappy) { awayFromBottom = away } }
            }
            .refreshable { await store.refresh() }
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .trailing, spacing: 8) {
                    if awayFromBottom {
                        jumpToLatestButton
                            .padding(.trailing)
                            .transition(.scale.combined(with: .opacity))
                    }
                    if canEdit {
                        composer(store)
                    }
                }
            }
            .navigationTitle(issue.identifier)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    actionsMenu(issue, store: store)
                }
            }
            .sheet(isPresented: $editingLabels) {
                LabelPickerSheet(selected: issue.labels) { label in
                    Task { await store.toggleLabel(label) }
                }
                .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $addingBlocker) {
                IssuePickerSheet(
                    title: "Add Blocker",
                    search: IssueSearchStore(api: session.api, excluding: Set(issue.blockedBy.map(\.id) + [issue.id]))
                ) { blocker in
                    Task { await store.addBlocker(blocker.id) }
                }
            }
            .sheet(isPresented: $editingStartDate) {
                DatePickerSheet(title: "Start Date", initial: issue.startDate.flatMap(DueDate.parse)) { date in
                    Task { await store.setStartDate(date.map(DueDate.format)) }
                }
                .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $choosingParent) {
                IssuePickerSheet(title: "Set Parent Issue", search: IssueSearchStore(api: session.api, excluding: [issue.id])) { parent in
                    Task { await store.setParent(parent.id) }
                }
            }
            .confirmationDialog("Delete \(issue.identifier)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete Issue", role: .destructive) {
                    Task {
                        if await store.deleteIssue() { dismiss() }
                    }
                }
            } message: {
                Text("The issue, its comments and its attachments are deleted. This can't be undone.")
            }
        }
        .onRealtimeEvent(
            session,
            perform: { event in
                await store.apply(event)
                await subIssues?.apply(event)
                await runs?.apply(event)
            },
            onReconnect: {
                await store.refresh()
                await subIssues?.refresh()
                await runs?.refresh()
            }
        )
        .errorAlert(Binding(get: { store.mutationError }, set: { if $0 == nil { store.clearError() } }))
    }

    private func header(_ issue: MulticaKit.Issue, store: IssueDetailStore) -> some View {
        TextField("Issue title", text: $titleDraft, axis: .vertical)
            .font(.title2.bold())
            .focused($titleFocused)
            .disabled(!canEdit)
            .submitLabel(.done)
            .accessibilityIdentifier("issue.title")
            .onAppear { titleDraft = issue.title }
            .onChange(of: issue.title) { _, title in
                if !titleFocused { titleDraft = title }
            }
            .onChange(of: titleDraft) { _, text in
                // Titles are one line: Return commits instead of adding a newline.
                guard text.contains(where: \.isNewline) else { return }
                titleDraft = text.filter { !$0.isNewline }
                titleFocused = false
            }
            .onChange(of: titleFocused) { _, focused in
                guard !focused else { return }
                if titleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    titleDraft = issue.title
                } else {
                    Task { await store.setTitle(titleDraft) }
                }
            }
    }

    @ViewBuilder
    private func descriptionSection(_ issue: MulticaKit.Issue, store: IssueDetailStore) -> some View {
        if let binding = Binding($descriptionDraft) {
            VStack(alignment: .trailing, spacing: 8) {
                MarkdownEditor(
                    text: binding,
                    upload: { file in
                        let attachment = await store.upload(file.data, filename: file.filename, contentType: file.contentType)
                        if let attachment { descriptionAttachmentIDs.append(attachment.id) }
                        return attachment
                    }
                )
                .accessibilityIdentifier("issue.description.editor")
                HStack {
                    Button("Cancel") {
                        descriptionDraft = nil
                        descriptionAttachmentIDs = []
                    }
                    Button("Save") {
                        let text = binding.wrappedValue
                        let ids = descriptionAttachmentIDs
                        descriptionDraft = nil
                        descriptionAttachmentIDs = []
                        Task { await store.setDescription(text, attachmentIDs: ids) }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        } else if let description = issue.description, !description.isEmpty {
            MarkdownText(source: description)
                .font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .contextMenu {
                    if canEdit {
                        Button("Edit Description", systemImage: "pencil") { descriptionDraft = description }
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if canEdit {
                        Button("Edit Description", systemImage: "pencil") { descriptionDraft = description }
                            .labelStyle(.iconOnly)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .offset(y: -22)
                            .accessibilityIdentifier("issue.description.edit")
                    }
                }
        } else if canEdit {
            Button("Add a description…") { descriptionDraft = "" }
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("issue.description.edit")
        }
    }

    private func composer(_ store: IssueDetailStore) -> some View {
        let targets = steerTargets(store)
        return CommentComposer(
            text: $draft, replyTo: $replyTo, attachments: $draftAttachments, isSending: store.isSendingComment,
            focused: $composerFocused,
            steerTargets: targets, steer: $steerRuns,
            upload: { file in await store.upload(file.data, filename: file.filename, contentType: file.contentType) }
        ) {
            let body = CommentComposer.postBody(text: draft, attachments: draftAttachments)
            let isTopLevel = replyTo == nil
            let steerIDs = steerRuns ? targets.map(\.id) : []
            if await store.addComment(
                body, parentID: replyTo?.id, attachmentIDs: draftAttachments.map(\.id), steerTaskIDs: steerIDs)
            {
                draft = ""
                draftAttachments = []
                replyTo = nil
                steerRuns = true
                // A top-level comment lands at the end of the timeline.
                if isTopLevel {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(150))
                        jumpToLatest()
                    }
                }
            }
        }
    }

    /// The running turns the comment being written would join by default.
    private func steerTargets(_ store: IssueDetailStore) -> [AgentTask] {
        guard let runs else { return [] }
        let thread: Set<String>? = replyTo.map { entry in
            let root = entry.parentID ?? entry.id
            return Set([root] + store.timeline.filter { $0.parentID == root }.map(\.id))
        }
        return RunSteering.defaultTargets(
            active: runs.activeRuns, threadCommentIDs: thread, hasAttachments: !draftAttachments.isEmpty)
    }

    /// Floats above the composer once the reader scrolls up from the latest
    /// comments; ⌘↓ does the same with a hardware keyboard.
    /// Whether the jump-to-latest button shows, `distance` points above the end
    /// of the timeline. The button sits in the bottom inset, so showing or
    /// hiding it moves `distance` by up to its height. With a single threshold
    /// a position near it flipped the button on every layout pass and froze
    /// the main thread, so it appears and disappears at points further apart.
    static func showsJumpToLatest(distance: CGFloat, showing: Bool) -> Bool {
        showing ? distance > 120 : distance > 240
    }

    private var jumpToLatestButton: some View {
        Button("Jump to Latest", systemImage: "arrow.down") { jumpToLatest() }
            .labelStyle(.iconOnly)
            .font(.body.weight(.semibold))
            .frame(width: 40, height: 40)
            .background(.regularMaterial, in: Circle())
            .overlay(Circle().strokeBorder(.separator))
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
            .keyboardShortcut(.downArrow, modifiers: .command)
            .accessibilityIdentifier("issue.jump-to-latest")
    }

    private func jumpToLatest() {
        withAnimation(.smooth) { scrollPosition.scrollTo(edge: .bottom) }
    }

    private func jumpToTop() {
        withAnimation(.smooth) { scrollPosition.scrollTo(edge: .top) }
    }

    private func actionsMenu(_ issue: MulticaKit.Issue, store: IssueDetailStore) -> some View {
        Menu {
            if canEdit {
                if store.isSubscribed {
                    Button("Unsubscribe", systemImage: "bell.slash") { Task { await store.setSubscribed(false) } }
                } else {
                    Button("Subscribe", systemImage: "bell") { Task { await store.setSubscribed(true) } }
                }
                Section {
                    Button("Labels…", systemImage: "tag") { editingLabels = true }
                    Button("Add Blocker…", systemImage: "exclamationmark.octagon") { addingBlocker = true }
                    if issue.parentIssueID == nil {
                        Button("Set Parent Issue…", systemImage: "arrow.up.square") { choosingParent = true }
                    } else {
                        Button("Remove Parent", systemImage: "arrow.up.square") { Task { await store.setParent(nil) } }
                    }
                    Button("Start Date…", systemImage: "calendar.badge.clock") { editingStartDate = true }
                }
            }
            Section {
                Button("Jump to Latest", systemImage: "arrow.down.to.line") { jumpToLatest() }
                Button("Jump to Top", systemImage: "arrow.up.to.line") { jumpToTop() }
            }
            Section {
                ShareLink(item: issue.identifier + " " + issue.title)
                Button("Copy Identifier", systemImage: "number") { Clipboard.copy(issue.identifier) }
            }
            if canEdit {
                Section {
                    Button("Delete Issue", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                }
            }
        } label: {
            Label("Actions", systemImage: "ellipsis.circle")
        }
        .accessibilityIdentifier("issue.actions")
    }

    private func properties(_ issue: MulticaKit.Issue, store: IssueDetailStore) -> some View {
        let status = directory.statusDefinition(for: issue.status)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    Picker("Status", selection: Binding(get: { issue.status }, set: { new in Task { await store.setStatus(new) } })) {
                        ForEach(directory.orderedStatuses) { definition in
                            Label {
                                Text(definition.name)
                            } icon: {
                                StatusIcon(definition: definition)
                            }
                            .tag(definition.key)
                        }
                    }
                } label: {
                    PropertyChip {
                        StatusIcon(definition: status)
                    } text: {
                        Text(status.name)
                    }
                }

                Menu {
                    Picker("Priority", selection: Binding(get: { issue.priority }, set: { new in Task { await store.setPriority(new) } })) {
                        ForEach(IssuePriority.allCases, id: \.self) { priority in
                            Label {
                                Text(priority.displayName)
                            } icon: {
                                PriorityIcon(priority: priority)
                            }
                            .tag(priority)
                        }
                    }
                } label: {
                    PropertyChip {
                        PriorityIcon(priority: issue.priority)
                    } text: {
                        Text(issue.priority.displayName)
                    }
                }

                AssigneeMenu(current: issue.assignee) { assignee in
                    Task { await store.setAssignee(assignee) }
                }

                Menu {
                    Button("No Project") { Task { await store.setProject(nil) } }
                    ForEach(directory.projects.filter { $0.archivedAt == nil }) { project in
                        Button(project.title) { Task { await store.setProject(project.id) } }
                    }
                } label: {
                    PropertyChip {
                        Image(systemName: "square.stack.3d.up")
                    } text: {
                        Text(issue.projectID.flatMap { directory.project(id: $0)?.title } ?? String(localized: "Project"))
                    }
                }

                Button {
                    editingDueDate = true
                } label: {
                    PropertyChip {
                        Image(systemName: "calendar")
                    } text: {
                        Text(
                            issue.dueDate.flatMap(DueDate.parse)?.formatted(.dateTime.month(.abbreviated).day())
                                ?? String(localized: "Due date"))
                    }
                }
                .sheet(isPresented: $editingDueDate) {
                    DueDateSheet(initial: issue.dueDate.flatMap(DueDate.parse)) { date in
                        Task { await store.setDueDate(date.map(DueDate.format)) }
                    }
                    .presentationDetents([.medium, .large])
                }

                if issue.parentIssueID != nil {
                    StageMenu(current: issue.stage, maxStage: issue.stage ?? 0) { stage in
                        Task { await store.setStage(stage) }
                    } label: {
                        PropertyChip {
                            Image(systemName: "square.stack.3d.down.right")
                        } text: {
                            Text(issue.stage.map { "Stage \($0)" } ?? String(localized: "Stage"))
                        }
                    }
                }

                Button {
                    editingLabels = true
                } label: {
                    if issue.labels.isEmpty {
                        PropertyChip {
                            Image(systemName: "tag")
                        } text: {
                            Text("Labels")
                        }
                    } else {
                        HStack(spacing: 6) {
                            ForEach(issue.labels) { LabelChip(label: $0) }
                        }
                    }
                }
                .accessibilityIdentifier("issue.labels")
            }
            .buttonStyle(.plain)
            .disabled(!canEdit)
        }
        .scrollClipDisabled()
    }

    private func relations(_ issue: MulticaKit.Issue) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Blockers").font(.headline)
                Spacer()
                if canEdit {
                    Button("Add Blocker", systemImage: "plus") { addingBlocker = true }
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("issue.blockers.add")
                }
            }
            if issue.blockedBy.isEmpty && issue.blocking.isEmpty {
                Text("Not blocked by anything").foregroundStyle(.secondary)
            }
            ForEach(issue.blockedBy) { blocker in
                NavigationLink(value: IssueRoute(id: blocker.id)) {
                    Label {
                        Text("Blocked by \(blocker.identifier) · \(blocker.title)").lineLimit(1)
                    } icon: {
                        Image(systemName: blocker.closed == true ? "checkmark.circle" : "exclamationmark.octagon")
                            .foregroundStyle(blocker.closed == true ? .green : .red)
                    }
                }
                .contextMenu {
                    if canEdit {
                        Button("Remove Blocker", systemImage: "minus.circle", role: .destructive) {
                            Task { await store?.removeBlocker(blocker.id) }
                        }
                    }
                }
            }
            ForEach(issue.blocking) { blocked in
                NavigationLink(value: IssueRoute(id: blocked.id)) {
                    Label("Blocking \(blocked.identifier) · \(blocked.title)", systemImage: "arrow.turn.down.right")
                        .lineLimit(1)
                }
            }
        }
        .font(.subheadline)
    }
}

struct PropertyChip<Icon: View, Content: View>: View {
    @ViewBuilder var icon: Icon
    @ViewBuilder var text: Content

    var body: some View {
        HStack(spacing: 6) {
            icon
            text.lineLimit(1)
        }
        .font(.subheadline)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.fill.tertiary, in: Capsule())
        .contentShape(Capsule())
    }
}

struct AssigneeMenu: View {
    @Environment(WorkspaceDirectory.self) private var directory
    let current: ActorRef?
    let onSelect: (ActorRef?) -> Void

    var body: some View {
        Menu {
            Button("Unassigned", systemImage: "person.crop.circle.badge.xmark") { onSelect(nil) }
            Section("Agents") {
                ForEach(directory.agents.filter { !$0.isArchived }) { agent in
                    Button(agent.name) { onSelect(ActorRef(type: .agent, id: agent.id)) }
                }
            }
            if !directory.squads.isEmpty {
                Section("Squads") {
                    ForEach(directory.squads) { squad in
                        Button(squad.name) { onSelect(ActorRef(type: .squad, id: squad.id)) }
                    }
                }
            }
            Section("Members") {
                ForEach(directory.members.filter { $0.role != .guest }) { member in
                    Button(member.name) { onSelect(ActorRef(type: .member, id: member.userID)) }
                }
            }
        } label: {
            PropertyChip {
                if let current {
                    Avatar(
                        name: directory.name(of: current.type, id: current.id),
                        url: directory.avatarURL(of: current.type, id: current.id),
                        isAgent: current.type == .agent, size: 18)
                } else {
                    Image(systemName: "person.crop.circle.dashed")
                }
            } text: {
                Text(current.map { directory.name(of: $0.type, id: $0.id) } ?? String(localized: "Assignee"))
            }
        }
    }
}

struct DueDateSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var date: Date
    let onSave: (Date?) -> Void

    init(initial: Date?, onSave: @escaping (Date?) -> Void) {
        _date = State(initialValue: initial ?? .now)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            DatePicker("Due date", selection: $date, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .padding()
                .navigationTitle("Due Date")
                .inlineNavigationTitle()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            onSave(date); dismiss()
                        }
                    }
                    ToolbarItem(placement: .bottomToolbar) {
                        Button("Remove Due Date", role: .destructive) {
                            onSave(nil); dismiss()
                        }
                    }
                }
        }
        .macSheetFrame()
    }
}
