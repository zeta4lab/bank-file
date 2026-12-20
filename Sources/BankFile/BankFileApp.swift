import AppKit
import BankFileCore
import SwiftUI

extension Notification.Name {
    static let bankFileOpenURL = Notification.Name("net.zeta4.bank-file.openURL")
}

final class BankFileAppDelegate: NSObject, NSApplicationDelegate {
    nonisolated(unsafe) static var initialPendingURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let first = urls.first else { return }
        Self.initialPendingURLs.append(first)
        NotificationCenter.default.post(name: .bankFileOpenURL, object: first)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct BankFileApp: App {
    @NSApplicationDelegateAdaptor(BankFileAppDelegate.self) private var appDelegate
    @State private var vm = BankFileViewModel()
    @State private var savedPasswords = SavedPasswordsModel(
        store: MacOSKeychainStore(),
        authenticate: confirmDeviceOwner
    )

    var body: some Scene {
        WindowGroup(AppMetadata.appName) {
            MainWindowView(vm: vm)
                .onAppear {
                    if let url = BankFileAppDelegate.initialPendingURLs.popLast() {
                        vm.openFile(url: url)
                    } else if CommandLine.arguments.count > 1 {
                        let candidate = CommandLine.arguments[1]
                        if !candidate.hasPrefix("-"), FileManager.default.fileExists(atPath: candidate) {
                            vm.openFile(url: URL(fileURLWithPath: candidate))
                        }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .bankFileOpenURL)) { note in
                    if let url = note.object as? URL {
                        BankFileAppDelegate.initialPendingURLs.removeAll()
                        vm.openFile(url: url)
                    }
                }
        }
        .defaultSize(width: 1120, height: 700)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("파일 열기...") {
                    vm.pickAndOpenFile()
                }
                .keyboardShortcut("o", modifiers: .command)

                OpenSavedPasswordsButton(title: "저장된 비밀번호...")
                    .keyboardShortcut("k", modifiers: [.command, .shift])

                Divider()

                Menu("내보내기") {
                    ForEach(ExportFormat.allCases, id: \.self) { fmt in
                        Button("\(fmt.displayName) (.\(fmt.fileExtension))...") {
                            vm.exportToFile(format: fmt)
                        }
                        .disabled(vm.document == nil)
                    }
                }

                Divider()

                Button("열린 문서 닫기 (메모리 비우기)") {
                    vm.closeDocument()
                }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(vm.document == nil)
            }
        }

        Window("저장된 비밀번호", id: OpenSavedPasswordsButton.windowID) {
            SavedPasswordsView(model: savedPasswords)
        }
        .defaultSize(width: 560, height: 380)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
    }
}
