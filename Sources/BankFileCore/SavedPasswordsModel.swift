import Foundation
import Observation

/// State behind the app's "저장된 비밀번호" window: list, add, change, delete, and reveal.
/// A password is revealed only after `authenticate` succeeds, and is cleared again after `revealDuration`.
@MainActor
@Observable
public final class SavedPasswordsModel {
    public struct Revealed: Equatable {
        public let profile: String
        public let password: String
    }

    public enum SaveResult: Equatable {
        case saved
        /// Nothing was written: the entry exists and `replacing` was false.
        case alreadyExists
        case failed
    }

    /// Returns false when the user cancels. Throws when authentication is unavailable or fails.
    public typealias Authenticator = @MainActor (_ reason: String) async throws -> Bool

    public struct Entry: Equatable, Identifiable, Sendable {
        public let id: String
        public let isSaved: Bool
        /// Saved by 0.2.x under a name that is no longer used.
        public var isLegacy: Bool { id != SavedPassword.id }

        public init(id: String, isSaved: Bool) {
            self.id = id
            self.isSaved = isSaved
        }
    }

    /// The one current entry, saved or not, followed by any saved under other names by 0.2.x.
    public private(set) var entries: [Entry] = []
    public private(set) var revealed: Revealed?
    public var errorMessage: String?

    private let store: any PasswordKeychainStore
    private let authenticate: Authenticator
    private let revealDuration: Duration
    private var hideTask: Task<Void, Never>?
    /// Bumped by `hide()` so an authentication that finishes late cannot reveal anything.
    private var revealToken = 0

    public init(
        store: any PasswordKeychainStore,
        revealDuration: Duration = .seconds(20),
        authenticate: @escaping Authenticator
    ) {
        self.store = store
        self.revealDuration = revealDuration
        self.authenticate = authenticate
    }

    public func reload() {
        do {
            let saved = try store.listProfiles()
            entries = [Entry(id: SavedPassword.id, isSaved: saved.contains(SavedPassword.id))]
                + saved.filter { $0 != SavedPassword.id }.map { Entry(id: $0, isSaved: true) }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    public func save(password: String, replacing: Bool) -> SaveResult {
        hide()
        errorMessage = nil
        do {
            // Ask the store, not the list: the CLI may have added the entry since the last reload.
            if !replacing, try store.exists(profile: SavedPassword.id) {
                reload()
                return .alreadyExists
            }
            try store.set(password: password, profile: SavedPassword.id)
        } catch {
            errorMessage = error.localizedDescription
            return .failed
        }
        reload()
        return .saved
    }

    public func delete(profile: String) {
        hide()
        errorMessage = nil
        do {
            _ = try store.delete(profile: profile)
        } catch {
            errorMessage = error.localizedDescription
        }
        reload()
    }

    public func reveal(profile: String) async {
        hide()
        errorMessage = nil
        let token = revealToken
        do {
            guard try await authenticate("저장된 비밀번호 보기") else { return }
            guard token == revealToken else { return }
            guard let password = try store.get(profile: profile) else {
                reload()
                errorMessage = "‘\(profile)’에 저장된 비밀번호가 없습니다."
                return
            }
            revealed = Revealed(profile: profile, password: password)
        } catch {
            if token == revealToken {
                errorMessage = error.localizedDescription
            }
            return
        }
        hideTask = Task { [weak self, revealDuration] in
            try? await Task.sleep(for: revealDuration)
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    public func hide() {
        revealToken += 1
        hideTask?.cancel()
        hideTask = nil
        revealed = nil
    }
}
