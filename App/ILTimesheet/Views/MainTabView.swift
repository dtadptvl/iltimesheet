import SwiftUI
import UIKit
import UniformTypeIdentifiers
import ILTimesheetCore

enum AppTab: Hashable {
    case attendance
    case workers
    case payroll
    case reports
}

struct MainTabView: View {
    @EnvironmentObject private var store: AppStore
    @State private var selectedTab: AppTab = Self.initialTabFromLaunchArgs()
    @State private var showSettings = false

    private static func initialTabFromLaunchArgs() -> AppTab {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--tab-workers") { return .workers }
        if args.contains("--tab-payroll") { return .payroll }
        if args.contains("--tab-reports") { return .reports }
        #endif
        return .attendance
    }

    var body: some View {
        ZStack(alignment: .top) {
            TabView(selection: $selectedTab) {
                AttendanceTabView(onOpenSettings: { showSettings = true })
                    .tabItem {
                        Label("Chấm công", systemImage: "clock.badge.checkmark")
                    }
                    .tag(AppTab.attendance)

                WorkersTabView(onOpenSettings: { showSettings = true })
                    .tabItem {
                        Label("Nhân công", systemImage: "person.2")
                    }
                    .tag(AppTab.workers)

                PayrollTabView(onOpenSettings: { showSettings = true })
                    .tabItem {
                        Label("Trả lương", systemImage: "banknote")
                    }
                    .tag(AppTab.payroll)

                ReportsTabView(onOpenSettings: { showSettings = true })
                    .tabItem {
                        Label("Báo cáo", systemImage: "chart.bar.doc.horizontal")
                    }
                    .tag(AppTab.reports)
            }
            .sheet(isPresented: $showSettings) {
                SettingsAndSyncSheet()
                    .environmentObject(store)
            }

            if let toast = store.successToast {
                Text(toast)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.accentColor.gradient, in: Capsule())
                    .shadow(color: .black.opacity(0.16), radius: 8, y: 4)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.successToast)
        .alert("Thông báo", isPresented: Binding(
            get: { store.errorBanner != nil },
            set: { if !$0 { store.errorBanner = nil } }
        )) {
            Button("Đóng", role: .cancel) { store.errorBanner = nil }
        } message: {
            Text(store.errorBanner ?? "")
        }
    }
}

struct SyncToolbarButton: View {
    @EnvironmentObject private var store: AppStore
    let onOpenSettings: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button {
                if store.auth.isPaired {
                    Task { await store.syncNow() }
                } else {
                    onOpenSettings()
                }
            } label: {
                HStack(spacing: 4) {
                    if store.isSyncing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: syncIconName)
                            .foregroundStyle(syncColor)
                    }
                    if store.unresolvedConflictsCount > 0 {
                        Text("\(store.unresolvedConflictsCount)")
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.red, in: Capsule())
                    } else if store.pendingChangesCount > 0 {
                        Text("\(store.pendingChangesCount)")
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.orange, in: Capsule())
                    }
                }
            }
            .accessibilityLabel("Đồng bộ máy chủ")

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape")
            }
            .accessibilityLabel("Cài đặt và đồng bộ")
        }
    }

    private var syncIconName: String {
        if !store.isOnline { return "wifi.slash" }
        if store.unresolvedConflictsCount > 0 { return "exclamationmark.triangle.fill" }
        if !store.auth.isPaired { return "server.rack" }
        if store.pendingChangesCount > 0 { return "arrow.triangle.2.circlepath.circle.fill" }
        return "checkmark.icloud.fill"
    }

    private var syncColor: Color {
        if !store.isOnline { return .secondary }
        if store.unresolvedConflictsCount > 0 { return .red }
        if !store.auth.isPaired { return .secondary }
        if store.pendingChangesCount > 0 { return .orange }
        return .green
    }
}

struct StatusBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct FileImportPicker: UIViewControllerRepresentable {
    let allowedContentTypes: [UTType]
    let onPick: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: allowedContentTypes, asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let first = urls.first {
                onPick(first)
            }
        }
    }
}
