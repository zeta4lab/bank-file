import BankFileCLICore
import Foundation

@main
struct BankFileCLIEntry {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        let app = CLIApp()
        let code = app.run(arguments: args)
        exit(code.rawValue)
    }
}
