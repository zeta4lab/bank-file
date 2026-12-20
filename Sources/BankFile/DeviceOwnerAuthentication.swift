import LocalAuthentication

/// Touch ID, Apple Watch, or the Mac login password. Returns false when the user cancels.
@MainActor
func confirmDeviceOwner(reason: String) async throws -> Bool {
    let context = LAContext()
    do {
        return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
    } catch let error as LAError where [.userCancel, .appCancel, .systemCancel].contains(error.code) {
        return false
    }
}
