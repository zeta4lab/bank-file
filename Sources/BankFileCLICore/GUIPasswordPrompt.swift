import AppKit
import BankFileCore
import Foundation

public struct GUIPasswordPromptRequest: Sendable, Equatable {
    public let title: String
    public let subtitle: String
    public let confirmButtonTitle: String
    public let errorNotice: String?
    public let allowSaveToKeychain: Bool
    /// A password is already saved, so saving replaces it.
    public let replacesSavedPassword: Bool

    public init(
        title: String,
        subtitle: String,
        confirmButtonTitle: String = "복호화",
        errorNotice: String? = nil,
        allowSaveToKeychain: Bool = true,
        replacesSavedPassword: Bool = false
    ) {
        self.title = title
        self.subtitle = subtitle
        self.confirmButtonTitle = confirmButtonTitle
        self.errorNotice = errorNotice
        self.allowSaveToKeychain = allowSaveToKeychain
        self.replacesSavedPassword = replacesSavedPassword
    }
}

public struct GUIPasswordPromptResult: Sendable, Equatable {
    public let password: String
    public let saveToKeychain: Bool

    public init(password: String, saveToKeychain: Bool) {
        self.password = password
        self.saveToKeychain = saveToKeychain
    }
}

/// Presents a native macOS `NSAlert` with `NSSecureTextField` directly to the desktop user
/// so CLI / AI agents can decrypt bank workbooks without ever seeing the password in chat or logs.
public enum GUIPasswordPrompt {
    public static func prompt(_ request: GUIPasswordPromptRequest) -> GUIPasswordPromptResult? {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { presentOnMain(request) }
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated { presentOnMain(request) }
        }
    }

    @MainActor
    private static func presentOnMain(_ request: GUIPasswordPromptRequest) -> GUIPasswordPromptResult? {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = request.title
        if let err = request.errorNotice, !err.isEmpty {
            alert.informativeText = "\(request.subtitle)\n\n⚠️ \(err)"
        } else {
            alert.informativeText = request.subtitle
        }
        alert.addButton(withTitle: request.confirmButtonTitle)
        alert.addButton(withTitle: "취소")

        let containerHeight: CGFloat = request.allowSaveToKeychain ? 56 : 28
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: containerHeight))

        let field = NSSecureTextField(
            frame: NSRect(x: 0, y: request.allowSaveToKeychain ? 30 : 2, width: 320, height: 24)
        )
        field.placeholderString = "비밀번호 입력 (에이전트·로그에 비노출)"
        container.addSubview(field)

        var saveCheckbox: NSButton?
        if request.allowSaveToKeychain {
            let cb = NSButton(
                checkboxWithTitle: request.replacesSavedPassword
                    ? "Keychain에 저장된 기존 비밀번호 바꾸기"
                    : "macOS Keychain에 저장",
                target: nil,
                action: nil
            )
            cb.frame = NSRect(x: 0, y: 2, width: 320, height: 20)
            cb.state = .off
            container.addSubview(cb)
            saveCheckbox = cb
        }

        alert.accessoryView = container
        alert.window.initialFirstResponder = field
        alert.window.level = .floating

        let response = alert.runModal()
        let entered = field.stringValue
        let shouldSave = saveCheckbox?.state == .on
        field.stringValue = ""

        guard response == .alertFirstButtonReturn, !entered.isEmpty else {
            return nil
        }
        return GUIPasswordPromptResult(password: entered, saveToKeychain: shouldSave)
    }
}
