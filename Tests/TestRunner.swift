import Foundation

@main
struct TestRunner {
    static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)   // keep the output when piped, even if a test crashes
        let arguments = CommandLine.arguments
        guard arguments.count == 20 else {
            print("usage: SoundFinderTests <schema.sql> <schema_v8.sql> <schema_v9.sql> <schema_v10.sql> <schema_v11.sql> <schema_v12.sql> <schema_v13.sql> <schema_v14.sql> <schema_v15.sql> <schema_v16.sql> <schema_v17.sql> <schema_v18.sql> <schema_v19.sql> <schema_v20.sql> <schema_v21.sql> <schema_v22.sql> <schema_v23.sql> <schema_v24.sql> <schema_v25.sql>")
            exit(2)
        }
        let context = Context(
            schema: URL(fileURLWithPath: arguments[1]), schemaV8: URL(fileURLWithPath: arguments[2]),
            schemaV9: URL(fileURLWithPath: arguments[3]), schemaV10: URL(fileURLWithPath: arguments[4]),
            schemaV11: URL(fileURLWithPath: arguments[5]),
            schemaV12: URL(fileURLWithPath: arguments[6]), schemaV13: URL(fileURLWithPath: arguments[7]),
            schemaV14: URL(fileURLWithPath: arguments[8]), schemaV15: URL(fileURLWithPath: arguments[9]),
            schemaV16: URL(fileURLWithPath: arguments[10]), schemaV17: URL(fileURLWithPath: arguments[11]),
            schemaV18: URL(fileURLWithPath: arguments[12]),
            schemaV19: URL(fileURLWithPath: arguments[13]), schemaV20: URL(fileURLWithPath: arguments[14]),
            schemaV21: URL(fileURLWithPath: arguments[15]),
            schemaV22: URL(fileURLWithPath: arguments[16]),
            schemaV23: URL(fileURLWithPath: arguments[17]),
            schemaV24: URL(fileURLWithPath: arguments[18]),
            schemaV25: URL(fileURLWithPath: arguments[19]))
        for (name, body) in identityTests + playerTests + catalogTests + importTests + loudnessTests + organisationTests + masterTests + listTests + structureTests + reviewTests + healthTests + musicTests + renameTests + spatialTests + syncTests + freesoundTests + stemsTests + editTests + powerTests + usesTests + shareTests + cloudTests + importSheetTests + benchTests + shortcutTests + roomTests + clubTests + studioTests + intelligenceTests + clapTests + trackInfoTests + importDeskTests + djTests {
            let before = failures
            do {
                try await body(context)
            } catch {
                failures += 1
                print("    threw: \(error)")
            }
            print(failures == before ? "PASS  \(name)" : "FAIL  \(name)")
        }
        print("\(checks) checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
