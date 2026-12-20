/// The single Keychain entry shared by the app, the CLI, and the agent skill.
/// KakaoBank and TossBank statements open with the same password, so there is one entry for both.
public enum SavedPassword {
    /// The Keychain account. Changing it would orphan passwords people have already saved.
    public static let id = "생년월일(6자리)"
    /// The account 0.2.x used. It is still read when `id` has not been saved yet.
    public static let legacyID = "default"

    /// Name of the item in Keychain Access, so it is clear which app made it.
    public static func keychainLabel(for id: String) -> String {
        "BankFile \(id)"
    }

    /// The saved entry to open a file with.
    public static func current(in savedIDs: [String]) -> String? {
        [id, legacyID].first(where: savedIDs.contains)
    }
}
