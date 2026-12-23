import Foundation

let given = Array(CommandLine.arguments.dropFirst())
if given.contains("--cut") {
    CommandLineMode.run(given)
} else {
    CutterApp.main()
}
