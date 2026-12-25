import Foundation

@main
struct AC4DecoderOptionsSmoke {
    static func main() throws {
        precondition(AC4PresentationRoute(minimalCompatibilityLevel: 0) == .immersiveStereo)
        precondition(AC4PresentationRoute(minimalCompatibilityLevel: 1) == .channelBased)
        precondition(AC4PresentationRoute(minimalCompatibilityLevel: 2) == .channelBased)
        precondition(AC4PresentationRoute(minimalCompatibilityLevel: 3) == .ajocL3)
        precondition(AC4PresentationRoute(minimalCompatibilityLevel: 4) == .ajocL4)
        precondition(AC4PresentationRoute(minimalCompatibilityLevel: 0).formatTitle == "AC-4 IMS")
        precondition(AC4PresentationRoute(minimalCompatibilityLevel: 3).formatTitle == "AC-4 L3")
        precondition(AC4PresentationRoute(minimalCompatibilityLevel: 4).formatTitle == "AC-4 L4")
        precondition(AC4PresentationRoute.channelOutput(for: 1)?.config == "5.1")
        precondition(AC4PresentationRoute.channelOutput(for: 1)?.channels == 6)
        precondition(AC4PresentationRoute.channelOutput(for: 2)?.config == "7.1.4")
        precondition(AC4PresentationRoute.channelOutput(for: 2)?.channels == 12)
        precondition(!AC4PresentationRoute(minimalCompatibilityLevel: nil).supportsAJOCAudio)
        let defaults = AC4DecoderOptions()
        precondition(defaults.presentationIndex == 0)

        let suite = "AC4DecoderOptionsSmoke.\(UUID().uuidString)"
        guard let preferences = UserDefaults(suiteName: suite) else {
            throw NSError(domain: "AC4DecoderOptionsSmoke", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Could not create isolated preferences"])
        }
        defer { preferences.removePersistentDomain(forName: suite) }

        var options = defaults
        options.presentationIndex = 4
        options.save(to: preferences)
        precondition(AC4DecoderOptions.load(from: preferences) == options)

        var outOfRange = options
        outOfRange.presentationIndex = 900
        preferences.set(try JSONEncoder().encode(outOfRange), forKey: AC4DecoderOptions.preferenceKey)
        let bounded = AC4DecoderOptions.load(from: preferences)
        precondition(bounded.presentationIndex == 512)
        print("AC-4 A-JOC presentation selection, persistence and range bounds passed")
    }
}
