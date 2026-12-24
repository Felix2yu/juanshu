import Darwin
import Foundation

@main
struct JuanshuCLIMain {
    static func main() async {
        signal(SIGPIPE, SIG_IGN)
        await JuanshuCLI.main()
    }
}
