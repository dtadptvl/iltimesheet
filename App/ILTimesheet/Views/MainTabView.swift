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
    @State private var showSettings: Bool = Self.initialOpenSettingsFromLaunchArgs()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static func initialOpenSettingsFromLaunchArgs() -> Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--open-settings")
        #else
        return false
        #endif
    }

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
                        Label("Chấm công", systemImage: "clock.fill")
                    }
                    .tag(AppTab.attendance)

                WorkersTabView(onOpenSettings: { showSettings = true })
                    .tabItem {
                        Label("Nhân công", systemImage: "person.2.fill")
                    }
                    .tag(AppTab.workers)

                PayrollTabView(onOpenSettings: { showSettings = true })
                    .tabItem {
                        Label("Bảng lương", systemImage: "banknote.fill")
                    }
                    .tag(AppTab.payroll)

                ReportsTabView(onOpenSettings: { showSettings = true })
                    .tabItem {
                        Label("Báo cáo", systemImage: "chart.bar.fill")
                    }
                    .tag(AppTab.reports)
            }
            .tint(DSColor.primary)
            .sheet(isPresented: $showSettings) {
                SettingsAndSyncSheet()
                    .environmentObject(store)
            }

            if let toast = store.successToast {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DSColor.primaryInk)
                        .accessibilityHidden(true)
                    Text(toast)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DSColor.primaryInk)
                        .lineLimit(2)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .background(DSColor.primary, in: Capsule())
                .overlay(Capsule().strokeBorder(DSColor.border, lineWidth: 0.75))
                .padding(.horizontal, DSSpacing.lg)
                .padding(.top, 8)
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? .none : .easeInOut(duration: 0.2), value: store.successToast)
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
                    DSHaptics.impactLight()
                    Task { await store.syncNow() }
                } else {
                    onOpenSettings()
                }
            } label: {
                HStack(spacing: 5) {
                    if store.isSyncing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: syncIconName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(syncColor)
                    }
                    if store.unresolvedConflictsCount > 0 {
                        Text("\(store.unresolvedConflictsCount)")
                            .font(.caption2.bold().monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(DSColor.destructive, in: Capsule())
                    } else if store.pendingChangesCount > 0 {
                        Text("\(store.pendingChangesCount)")
                            .font(.caption2.bold().monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(DSColor.warning, in: Capsule())
                    }
                }
                .frame(minWidth: 36, minHeight: 36)
            }
            .accessibilityLabel(accessibilitySyncLabel)

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape.fill")
                    .font(.subheadline)
                    .foregroundStyle(DSColor.inkSecondary)
                    .frame(minWidth: 36, minHeight: 36)
            }
            .accessibilityLabel("Cài đặt")
        }
    }

    private var accessibilitySyncLabel: String {
        if store.unresolvedConflictsCount > 0 {
            return "Có \(store.unresolvedConflictsCount) mục cần kiểm tra đồng bộ"
        }
        if store.pendingChangesCount > 0 {
            return "Đang chờ lưu lên máy chủ \(store.pendingChangesCount) thay đổi"
        }
        return store.auth.isPaired ? "Đồng bộ dữ liệu" : "Mở cài đặt kết nối"
    }

    private var syncIconName: String {
        switch store.syncState {
        case .offline: return "wifi.slash"
        case .conflicted, .unauthorized, .failedPermanent: return "exclamationmark.triangle.fill"
        case .failedRetryScheduled: return "arrow.clockwise.circle.fill"
        case .pending: return "arrow.triangle.2.circlepath.circle.fill"
        case .syncing: return "arrow.triangle.2.circlepath"
        case .idle:
            return store.auth.isPaired ? "checkmark.icloud.fill" : "icloud.slash"
        }
    }

    private var syncColor: Color {
        switch store.syncState {
        case .offline: return DSColor.inkMuted
        case .conflicted, .unauthorized, .failedPermanent: return DSColor.destructive
        case .failedRetryScheduled, .pending: return DSColor.warning
        case .syncing: return DSColor.primary
        case .idle:
            return store.auth.isPaired ? DSColor.success : DSColor.inkMuted
        }
    }
}

struct StatusBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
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
    let onPicked: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPicked: onPicked) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: allowedContentTypes, asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPicked: (URL) -> Void
        init(onPicked: @escaping (URL) -> Void) { self.onPicked = onPicked }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first {
                onPicked(url)
            }
        }
    }
}
