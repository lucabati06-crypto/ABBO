import SwiftUI
import ABBOCore

/// Left sidebar (spec §12): Chat, Search, Calendar, categories as filters, Statistics, History, profile.
struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var newCategory: ActivityCategory?

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            List(selection: $model.selection) {
                Section {
                    Label("Chat", systemImage: "bubble.left").tag(SidebarItem.chat)
                    Label("Search", systemImage: "magnifyingglass").tag(SidebarItem.search)
                    Label("Calendar", systemImage: "calendar").tag(SidebarItem.calendar)
                }
                Section {
                    ForEach(model.categories, id: \.id) { category in
                        CategoryRow(category: category)
                    }
                    Button {
                        newCategory = ActivityCategory(name: "", colorHex: "#8E8E93", sortOrder: model.categories.count)
                    } label: {
                        Label("Add category", systemImage: "plus")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(ABBOColor.secondaryText)
                    if model.filter.isActive {
                        Button("Show all categories") { model.filter = .all }
                            .buttonStyle(.plain)
                            .font(ABBOFont.caption)
                            .foregroundStyle(ABBOColor.secondaryText)
                    }
                } header: {
                    Text("Categories")
                }
                Section {
                    Label("Statistics & Goals", systemImage: "chart.bar").tag(SidebarItem.statistics)
                    Label("History", systemImage: "clock.arrow.circlepath").tag(SidebarItem.history)
                }
            }
            .listStyle(.sidebar)

            Divider()
            Button {
                model.selection = .profile
            } label: {
                HStack(spacing: ABBOSpacing.s) {
                    Image(systemName: "person.crop.circle.fill").font(.title2)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(model.preferences.displayName.isEmpty ? "Profile" : model.preferences.displayName)
                            .font(ABBOFont.callout)
                        Text("Profile").font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(ABBOSpacing.m)
        }
        .sheet(item: $newCategory) { category in
            CategoryEditor(category: category, isNew: true)
        }
    }
}

/// Clicking a category filters the calendar; several can be selected together (spec §12).
private struct CategoryRow: View {
    @Environment(AppModel.self) private var model
    let category: ActivityCategory
    @State private var editing = false
    @State private var confirmDelete = false

    var body: some View {
        let selected = model.filter.categoryIDs.contains(category.id)
        Button {
            if selected { model.filter.categoryIDs.remove(category.id) } else { model.filter.categoryIDs.insert(category.id) }
            model.filter.includeUncategorized = model.filter.categoryIDs.isEmpty
            if model.selection != .calendar { model.selection = .calendar }
        } label: {
            HStack(spacing: ABBOSpacing.s) {
                CategoryDot(color: Color(hex: category.colorHex))
                Text(category.name)
                Spacer()
                if selected { Image(systemName: "checkmark").font(.caption).foregroundStyle(ABBOColor.secondaryText) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint("Shows only this category in the calendar")
        .contextMenu {
            Button("Edit…") { editing = true }
            Button("Delete…", role: .destructive) { confirmDelete = true }
        }
        .sheet(isPresented: $editing) { CategoryEditor(category: category, isNew: false) }
        .confirmationDialog("Delete \(category.name)?", isPresented: $confirmDelete) {
            Button("Delete category", role: .destructive) { model.deleteCategory(category.id) }
        } message: {
            Text("Activities in this category are kept and become uncategorized. You can undo this from History.")
        }
    }
}

/// Name, colour and default alerts of a category (spec §21, §39).
struct CategoryEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var category: ActivityCategory
    let isNew: Bool
    @State private var color: Color = .gray
    @State private var customAlerts = false
    @State private var alerts: [AlertRule] = []

    static let palette = ["#FF3B30", "#FF9500", "#FFCC00", "#34C759", "#30B0C7", "#5AC8FA", "#007AFF",
                          "#5856D6", "#AF52DE", "#FF2D55", "#A2845E", "#8E8E93"]

    var body: some View {
        VStack(alignment: .leading, spacing: ABBOSpacing.m) {
            Text(isNew ? "New category" : "Edit category").font(ABBOFont.title)
            TextField("Name", text: $category.name).textFieldStyle(.roundedBorder)
            Text("Colour").font(ABBOFont.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(28)), count: 6), spacing: ABBOSpacing.s) {
                ForEach(Self.palette, id: \.self) { hex in
                    Button { category.colorHex = hex } label: {
                        Circle().fill(Color(hex: hex)).frame(width: 24, height: 24)
                            .overlay(Circle().stroke(ABBOColor.primaryText, lineWidth: category.colorHex == hex ? 2 : 0).padding(-3))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(hex)
                }
            }
            ColorPicker("Custom colour", selection: $color, supportsOpacity: false)
                .onChange(of: color) { _, new in category.colorHex = new.hexString }
            Toggle("Own alert settings for this category", isOn: $customAlerts)
            if customAlerts {
                AlertRulesEditor(rules: $alerts)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    category.name = category.name.trimmingCharacters(in: .whitespaces)
                    category.alerts = customAlerts ? AlertOverride(rules: alerts) : nil
                    category.updatedAt = Date()
                    model.saveCategory(category)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(category.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(ABBOSpacing.l)
        .frame(width: 380)
        .onAppear {
            color = Color(hex: category.colorHex)
            customAlerts = category.alerts != nil
            alerts = category.alerts?.rules ?? model.preferences.defaultAlerts
        }
    }
}

extension Color {
    /// "#RRGGBB" for the colour in sRGB.
    var hexString: String {
        let ns = NSColor(self).usingColorSpace(.sRGB) ?? .gray
        return String(format: "#%02X%02X%02X", Int(ns.redComponent * 255), Int(ns.greenComponent * 255), Int(ns.blueComponent * 255))
    }
}
