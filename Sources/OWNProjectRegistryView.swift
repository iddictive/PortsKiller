import AppKit
import SwiftUI

private typealias ProjectState<Value> = SwiftUI.State<Value>

/// Board filter is a local projection only. Project IDs never imply MCP access.
struct OWNProjectFilterBar: View {
    @ObservedObject var model: OWNTaskBoardModel
    @Binding var selection: OWNProjectFilter
    let registeredProjects: [ManualProject]
    @ProjectState private var managing = false

    private var registry: OWNProjectRegistryDocument { model.board?.registry ?? .empty }
    private var title: String {
        switch selection {
        case .all: "All tasks"
        case .unlinked: "Unlinked"
        case .project(let id): registry.projects[id]?.name ?? "Unavailable project"
        }
    }
    var body: some View {
        HStack(spacing: 8) {
            Menu {
                filterButton(.all, "All tasks")
                if !registry.projects.isEmpty {
                    filterButton(.unlinked, "Unlinked")
                    Divider()
                    ForEach(registry.sortedProjectIDs, id: \.self) { id in
                        filterButton(.project(id), projectLabel(id))
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "folder")
                    Text(verbatim: title).lineLimit(1)
                    Text("\(count(selection))").monospacedDigit().foregroundStyle(WorkspaceStyle.subtleInk)
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(WorkspaceStyle.inkPrimary)
                .padding(.horizontal, 8).frame(height: 26)
                .background(WorkspaceStyle.surfaceWell, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Filter tasks by project")
            .accessibilityIdentifier("own-board.project-filter")
            Button { managing = true } label: {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 28, height: 27).contentShape(Rectangle())
            }
            .buttonStyle(WorkspaceButton(restingFill: true))
            .help("Manage registered projects and checkouts")
            .accessibilityLabel("Manage projects")
            .accessibilityIdentifier("own-board.manage-projects")
            .disabled(model.board?.version != 2)
        }
        .sheet(isPresented: $managing) {
            OWNProjectManagementView(model: model, registeredProjects: registeredProjects, selection: $selection)
        }
    }
    private func count(_ filter: OWNProjectFilter) -> Int {
        model.board?.tasks.filter { filter.includes($0.id, registry: model.board?.projectRegistry) }.count ?? 0
    }
    private func projectLabel(_ id: String) -> String {
        let name = registry.projects[id]?.name ?? "Project"
        let duplicates = registry.projects.values.filter { $0.name == name }.count
        return duplicates > 1 ? "\(name) [\(id.prefix(8))]" : name
    }
    private func filterButton(_ filter: OWNProjectFilter, _ name: String) -> some View {
        Button { selection = filter } label: {
            if selection == filter { Label("\(name) (\(count(filter)))", systemImage: "checkmark") }
            else { Text("\(name) (\(count(filter)))") }
        }
    }
}

private struct OWNProjectManagementView: View {
    @ObservedObject var model: OWNTaskBoardModel
    let registeredProjects: [ManualProject]
    @Binding var selection: OWNProjectFilter
    @Environment(\.dismiss) private var dismiss
    @ProjectState private var mode: Mode = .project
    @ProjectState private var name = ""
    @ProjectState private var selectedProject: String?
    @ProjectState private var root: String?
    @ProjectState private var stamp: OWNProjectRevisionStamp?
    @ProjectState private var newID = UUID().uuidString.lowercased()
    @ProjectState private var selectingFolder = false

    enum Mode: String, CaseIterable, Identifiable { case project = "New project", checkout = "Register checkout"; var id: Self { self } }
    private var registry: OWNProjectRegistryDocument { model.board?.registry ?? .empty }
    private var isStale: Bool { stamp == nil || model.projectStamp() != stamp }
    private var proposedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool {
        guard model.canMutate, !isStale, !selectingFolder else { return false }
        switch mode {
        case .project: return registry.projects.count < 32 && OWNProjectRegistryDocument.validName(proposedName)
        case .checkout:
            return registry.checkouts.count < 64 && selectedProject.flatMap { registry.projects[$0] } != nil
                && root.map(OWNProjectRegistryDocument.validRoot) == true
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Projects").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 28, height: 28).contentShape(Rectangle()) }
                    .buttonStyle(WorkspaceButton(restingFill: true)).accessibilityLabel("Close projects")
                    .keyboardShortcut(.cancelAction)
            }
            WorkspaceSegmentedControl(options: Mode.allCases, selection: $mode, title: \.rawValue, horizontalPadding: 12, height: 28,
                                      trackColor: WorkspaceStyle.surfaceRail, activeColor: WorkspaceStyle.selected, expand: true)
                .onChange(of: mode) { _ in newID = UUID().uuidString.lowercased(); stamp = model.projectStamp() }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if mode == .project { projectForm } else { checkoutForm }
                    if isStale, model.isOnline {
                        Button("Review current revisions") { stamp = model.projectStamp() }
                            .buttonStyle(WorkspaceButton(restingFill: true))
                        Text("The board changed while this form was open.")
                            .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.caution)
                    }
                    if !model.isOnline {
                        Text("Offline: project registration is unavailable.").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.caution)
                    }
                    if let error = model.error { Text(verbatim: error).font(.system(size: 11.5)).foregroundStyle(WorkspaceStyle.caution) }
                    WorkspaceSeparator()
                    ForEach(registry.sortedProjectIDs, id: \.self) { id in
                        if let project = registry.projects[id] {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(verbatim: project.name).font(.system(size: 12, weight: .semibold))
                                    Spacer()
                                    Text("\(registry.checkoutIDs(forProject: id).count) checkouts")
                                        .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk)
                                }
                                ForEach(registry.checkoutIDs(forProject: id), id: \.self) { checkoutID in
                                    if let checkout = registry.checkouts[checkoutID] {
                                        Label(checkout.root, systemImage: "folder").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk)
                                            .lineLimit(2).textSelection(.enabled)
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .workspaceScrollEdges()
            HStack {
                Text("Association only. No file or agent permissions change.")
                    .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk)
                Spacer(minLength: 8)
                Button { submit() } label: {
                    Text(mode == .project ? "Create project" : "Verify & register")
                        .font(.system(size: 12, weight: .semibold)).padding(.horizontal, 10).frame(height: 30)
                }
                .buttonStyle(WorkspacePrimaryButton()).disabled(!valid)
                .accessibilityIdentifier("own-board.register-project-submit")
            }
        }
        .padding(16)
        .frame(minWidth: 400, idealWidth: 460, maxWidth: 540, minHeight: 240, idealHeight: 400, maxHeight: 520)
        .foregroundStyle(WorkspaceStyle.ink)
        .onAppear {
            stamp = model.projectStamp()
            if case .project(let id) = selection { selectedProject = id }
        }
    }
    private var projectForm: some View {
        VStack(alignment: .leading, spacing: 7) {
            WorkspaceTextField(placeholder: "Project name", text: $name, symbol: "folder", identifier: "own-board.project-name")
            if !registeredProjects.isEmpty {
                Menu("Use saved Dev project name") {
                    ForEach(registeredProjects) { project in
                        Button(project.name) { name = project.name }
                    }
                }.menuStyle(.borderlessButton)
            }
            Text("Create an identity before registering a checkout.").font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk)
        }
    }
    private var checkoutForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            if registry.projects.isEmpty {
                Text("Create a project first.").font(.system(size: 12)).foregroundStyle(WorkspaceStyle.mutedInk)
            } else {
                Menu(selectedProject.flatMap { registry.projects[$0]?.name } ?? "Select registered project") {
                    ForEach(registry.sortedProjectIDs, id: \.self) { id in
                        Button("\(registry.projects[id]?.name ?? "Project") [\(id.prefix(8))]") { selectedProject = id }
                    }
                }.menuStyle(.borderlessButton)
                if !registeredProjects.isEmpty {
                    Menu("Choose saved Dev folder") {
                        ForEach(registeredProjects) { project in
                            Button(project.name) { root = project.cwd }
                        }
                    }.menuStyle(.borderlessButton)
                }
                HStack(alignment: .center, spacing: 8) {
                    Text(root ?? "No checkout selected").font(.system(size: 11.5)).foregroundStyle(WorkspaceStyle.inkPrimary)
                        .lineLimit(2).textSelection(.enabled)
                    Spacer(minLength: 6)
                    Button("Choose folder…") { chooseFolder() }
                        .buttonStyle(WorkspaceButton(restingFill: true)).disabled(selectingFolder)
                }
                Text("Select the exact Git checkout root within an approved host folder. The local bridge verifies its identity.")
                    .font(.system(size: 11)).foregroundStyle(WorkspaceStyle.mutedInk)
            }
        }
    }
    private func chooseFolder() {
        guard let window = NSApp.keyWindow else { return }
        selectingFolder = true
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false; panel.resolvesAliases = false
        panel.prompt = "Select checkout"
        if let root { panel.directoryURL = URL(fileURLWithPath: root, isDirectory: true) }
        panel.beginSheetModal(for: window) { result in
            Task { @MainActor in
                selectingFolder = false
                if result == .OK, let url = panel.url { root = url.path }
            }
        }
    }
    private func submit() {
        guard valid, let stamp else { return }
        let id = newID
        let selectedMode = mode
        let name = proposedName
        let projectID = selectedProject
        let root = root
        Task {
            let confirmed: Bool
            if selectedMode == .project {
                confirmed = await model.registerProject(id: id, name: name, stamp: stamp)
            } else if let projectID, let root {
                confirmed = await model.registerCheckout(id: id, projectID: projectID, root: root, stamp: stamp)
            } else { return }
            if confirmed {
                if selectedMode == .project {
                    selection = .project(id); selectedProject = id; mode = .checkout
                } else if let projectID { selection = .project(projectID) }
                self.stamp = model.projectStamp(); newID = UUID().uuidString.lowercased()
                self.root = nil; self.name = ""
            }
        }
    }
}

struct OWNTaskCheckoutView: View {
    @ObservedObject var model: OWNTaskBoardModel
    let task: OWNTaskBoardDocument.TaskRecord
    @ProjectState private var pending: Pending?
    private struct Pending {
        let checkoutID: String
        let title: String
        let unlink: Bool
        let stamp: OWNProjectRevisionStamp
    }
    private var registry: OWNProjectRegistryDocument { model.board?.registry ?? .empty }
    private var associated: String? { registry.links[task.id] }
    private var mutable: Bool { model.canMutate && model.board?.version == 2 && task.status != .claimed }
    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                if let id = associated, let checkout = registry.checkouts[id] {
                    Text(registry.projects[checkout.projectID]?.name ?? "Project").font(.system(size: 12, weight: .medium))
                    Text(verbatim: checkout.root).font(.system(size: 10.5)).lineLimit(2).textSelection(.enabled)
                } else { Text("No checkout linked").font(.system(size: 11.5)) }
            }.foregroundStyle(WorkspaceStyle.mutedInk)
            Spacer(minLength: 6)
            if let id = associated, let checkout = registry.checkouts[id] {
                Button("Unlink") { prepare(id, checkout, unlink: true) }
                    .buttonStyle(WorkspaceButton(restingFill: true)).disabled(!mutable)
            } else {
                Menu("Attach checkout") {
                    ForEach(registry.sortedProjectIDs, id: \.self) { projectID in
                        if !registry.checkoutIDs(forProject: projectID).isEmpty {
                            Menu(registry.projects[projectID]?.name ?? "Project") {
                                ForEach(registry.checkoutIDs(forProject: projectID), id: \.self) { id in
                                    if let checkout = registry.checkouts[id] {
                                        Button(checkout.root) { prepare(id, checkout, unlink: false) }
                                    }
                                }
                            }
                        }
                    }
                }.menuStyle(.borderlessButton).disabled(!mutable || registry.checkouts.isEmpty)
            }
        }
        .help(task.status == .claimed ? "Release the claim before changing checkout associations." : "Association only; no access permissions change.")
        .accessibilityIdentifier("own-board.task-checkout")
        .alert(pending?.unlink == true ? "Unlink checkout?" : "Attach checkout?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { action in
            Button("Cancel", role: .cancel) { pending = nil }
            Button(action.unlink ? "Unlink" : "Attach", role: action.unlink ? .destructive : nil) {
                pending = nil
                Task { _ = await model.changeCheckout(taskID: task.id, checkoutID: action.checkoutID, unlink: action.unlink, stamp: action.stamp) }
            }
        } message: { action in
            Text("\(action.title)\n\nOnly the task's association changes. No file or agent permissions change.")
        }
    }
    private func prepare(_ id: String, _ checkout: OWNProjectRegistryDocument.Checkout, unlink: Bool) {
        guard let stamp = model.projectStamp(task: task), mutable else { return }
        pending = Pending(checkoutID: id, title: checkout.root, unlink: unlink, stamp: stamp)
    }
}
