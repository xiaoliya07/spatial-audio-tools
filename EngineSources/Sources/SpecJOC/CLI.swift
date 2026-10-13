import Foundation

@main struct SpecJOCCommand {
    static func main() {
        do {
            let args = CommandLine.arguments
            guard args.count == 3, args[1] == "inspect" else {
                throw SpecError.unsupported("current stage supports: specjoc inspect <m4a|mp4|ec3>; object PCM and ADM export are not implemented")
            }
            let result = try SpecInspector.inspect(URL(fileURLWithPath: args[2]))
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]))
            print("")
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8)); exit(1)
        }
    }
}
