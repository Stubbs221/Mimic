// Created by Василий Маслов on 09.10.2026.
import Foundation
import Testing
@testable import MimicCore

struct BuildWorkflowTests {
    let project = ProjectContext(path: "/private/tmp/Fixture", branch: "main", commit: "a", developerDirectory: "/fixture/Developer", appleTarget: .init(path: "Fixture.xcodeproj"))
    var parameters: BuildParameters { .init(scheme: "Fixture", destinationID: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA") }

    @Test func buildSummaryMatchesDetailExceptForTestIdentifiers() throws {
        var input = parameters
        input.operation = .test
        input.testIdentifiers = (0..<101).map { "Tests/Suite/test\($0)()" }
        var record = BuildActivity(project: project, parameters: input, source: "Fixture")
        record.status = .succeeded
        var details = try #require(BuildBridge.metadata(record).object)
        var fields = try #require(details["parameters"]?.object)
        #expect(fields.removeValue(forKey: "testIdentifiers")?.array?.count == 100)
        #expect(fields["testCount"] == .number(101) && fields["testIdentifiersTruncated"] == .bool(true))
        details["parameters"] = .object(fields)
        #expect(BuildBridge.summary(record) == .object(details))
    }

    @Test func selectedTestCountKeepsLegacyAndUnicodeIdentifierRules() {
        let cases = [["Tests/Suite/test()", "Tests/Suite/test()", "Тесты/Пример/проверка()"],
                     ["/Tests//Suite/test()/"], ["Tests/Suite/"], ["Tests/Suite/nested/test()"],
                     ["Tests/\u{0301}Suite/test()"], [""], ["///"], []]
        for identifiers in cases {
            var input = parameters
            input.operation = .test
            input.testIdentifiers = identifiers
            let record = BuildActivity(project: project, parameters: input, source: "Fixture")
            let expected = !identifiers.isEmpty && identifiers.allSatisfy { $0.split(separator: "/").count == 3 } ? Set(identifiers).count : nil
            #expect(record.selectedTestCount == expected)
        }
    }

    @Test func enumerationIsExplicitAndSelectedTestsAreExact() throws {
        var value = parameters; value.intent = .catalogue
        let command = try value.command(project: project, derivedDataPath: "/private/tmp/own", enumerationPath: "/private/tmp/tests.json")
        #expect(command.arguments.contains("-enumerate-tests")); #expect(command.arguments.contains("test"))
        #expect(!command.arguments.contains(where: { $0.hasPrefix("-only-testing:") }))
        value.intent = nil; value.operation = .test; value.testIdentifiers = ["FixtureTests/Checkout/testOne()", "FixtureTests/Checkout/testTwo()"]
        let tests = try value.command(project: project).arguments.filter { $0.hasPrefix("-only-testing:") }
        #expect(tests == value.testIdentifiers.map { "-only-testing:" + $0 })
        value.testIdentifiers = []; #expect(throws: BuildError.testsRequired) { try value.validate() }
    }
    @Test func hierarchicalEnumerationGroupsAndRejectsErrorPayloads() throws {
        let data = Data(#"{"values":[{"name":"Plan","children":[{"name":"FixtureTests","children":[{"name":"Checkout","children":[{"name":"testOne()"},{"name":"testTwo()"},{"name":"testOne()"}]}]}]}],"errors":[]}"#.utf8)
        let tests = try BuildTestCatalogue.parse(data)
        #expect(tests.map(\.id) == ["FixtureTests/Checkout/testOne()", "FixtureTests/Checkout/testTwo()"])
        #expect(tests.allSatisfy { $0.target == "FixtureTests" && $0.className == "Checkout" })
        #expect(throws: BuildError.catalogueResponse) { try BuildTestCatalogue.parse(Data(#"{"errors":["failure"],"values":[]}"#.utf8)) }
        #expect(throws: BuildError.catalogueResponse) { try BuildTestCatalogue.parse(Data(#"{"unrelated":[]}"#.utf8)) }
        #expect(try BuildTestCatalogue.parse(Data(#"{"values":[]}"#.utf8)).isEmpty)
    }
    @Test func catalogueIdentityIncludesRevisionToolchainSchemeDeviceAndConfiguration() {
        let catalogue = BuildTestCatalogue(project: project, developerDirectory: "/fixture/Developer", parameters: parameters, tests: [])
        #expect(catalogue.matches(project: project, parameters: parameters, developer: "/fixture/Developer"))
        var next = project; next.commit = "b"; #expect(!catalogue.matches(project: next, parameters: parameters, developer: "/fixture/Developer"))
        for changed in ["scheme", "device", "configuration"] {
            var value = parameters
            if changed == "scheme" { value.scheme = "Other" }; if changed == "device" { value.destinationID = UUID().uuidString }; if changed == "configuration" { value.configuration = "Release" }
            #expect(!catalogue.matches(project: project, parameters: value, developer: "/fixture/Developer"))
        }
        #expect(!catalogue.matches(project: project, parameters: parameters, developer: "/other/Developer"))
    }

    @Test func cataloguePagesPreserveFilteredOrderTotalsAndArgumentBudget() async throws {
        let tests = [
            BuildTest(id: "Tests/First/testAlpha()", target: "Tests", className: "First", name: "testAlpha()", caseIdentifiers: (0..<75).map { "a\($0)" }),
            BuildTest(id: "Tests/First/testSkipped()", target: "Tests", className: "First", name: "testSkipped()"),
            BuildTest(id: "Tests/Second/testAlpha()", target: "Tests", className: "Second", name: "testAlpha()", caseIdentifiers: (0..<30).map { "b\($0)" }),
            BuildTest(id: "Tests/Third/testAlpha()", target: "Tests", className: "Third", name: "testAlpha()", caseIdentifiers: ["c0"])
        ]
        let first = BridgeValue.object(try await TestCataloguePage.payload(tests, filter: "ALPHA", cursor: nil, limit: .number(2)))
        let items = try #require(first["tests"].array)
        #expect(items.map { $0["id"].string } == [tests[0].id, tests[2].id])
        #expect(items[0]["caseIdentifiers"].array?.count == 75 && items[0]["caseIdentifiersTruncated"] == .bool(false))
        #expect(items[1]["caseIdentifiers"].array?.count == 25 && items[1]["caseIdentifiersTruncated"] == .bool(true))
        #expect(first["nextCursor"] == .string(tests[2].id) && first["total"].integer == 3)

        let last = BridgeValue.object(try await TestCataloguePage.payload(tests, filter: "ALPHA", cursor: first["nextCursor"], limit: .number(2)))
        #expect(last["tests"].array?.map { $0["id"].string } == [tests[3].id])
        #expect(last["nextCursor"] == .null && last["total"].integer == 3)
        await #expect(throws: BuildError.context) { try await TestCataloguePage.payload(tests, filter: "ALPHA", cursor: .string(tests[1].id), limit: nil) }
        await #expect(throws: BuildError.arguments) { try await TestCataloguePage.payload(tests, filter: "", cursor: nil, limit: .number(101)) }
        let unfiltered = BridgeValue.object(try await TestCataloguePage.payload(tests, filter: "", cursor: .string(tests[1].id), limit: .number(1)))
        #expect(unfiltered["tests"].array?.first?["id"] == .string(tests[2].id) && unfiltered["total"].integer == 4)
    }
    @Test func productsMustBelongToThisBuildAndSimulator() throws {
        let data = Data(#"[{"target":"App","buildSettings":{"WRAPPER_EXTENSION":"app","TARGET_BUILD_DIR":"/private/tmp/own/Build/Products/Debug-iphonesimulator","FULL_PRODUCT_NAME":"App.app","PRODUCT_BUNDLE_IDENTIFIER":"fixture.app","PLATFORM_NAME":"iphonesimulator"}},{"target":"Foreign","buildSettings":{"WRAPPER_EXTENSION":"app","TARGET_BUILD_DIR":"/private/tmp/foreign","FULL_PRODUCT_NAME":"Foreign.app","PRODUCT_BUNDLE_IDENTIFIER":"foreign.app","PLATFORM_NAME":"iphonesimulator"}}]"#.utf8)
        let products = try BuildProduct.parse(settings: data, derivedData: URL(fileURLWithPath: "/private/tmp/own"), exists: { _ in true })
        #expect(products.count == 1); #expect(products[0].bundleIdentifier == "fixture.app")
        #expect(throws: BuildError.configuration) { try BuildProduct.parse(settings: data, derivedData: URL(fileURLWithPath: "/private/tmp/different"), exists: { _ in true }) }
    }
    @Test func settingsOutputIgnoresDiagnosticsAndPreservesQuotedBrackets() throws {
        let root = URL(fileURLWithPath: "/private/tmp/own")
        let target: [String: Any] = ["target": "App [QA]", "buildSettings": [
            "WRAPPER_EXTENSION": "app", "TARGET_BUILD_DIR": root.appendingPathComponent("Build/Products/Debug-iphonesimulator").path,
            "FULL_PRODUCT_NAME": "App.app", "PRODUCT_BUNDLE_IDENTIFIER": "fixture.app", "PLATFORM_NAME": "iphonesimulator",
            "OTHER_SWIFT_FLAGS": #"-D value=\"[quoted]\\path\""#, "NESTED": ["[", "]"]
        ]]
        for options: JSONSerialization.WritingOptions in [[], .prettyPrinted] {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: [target], options: options), as: UTF8.self)
            for prefix in ["", "2026-10-22 15:53:33.131 xcodebuild[9959:11309598] [MT] IDERunDestination: Supported platforms for the buildables in the current scheme is empty.\r\n", "[MT] diagnostic\n[]\n[{\"unrelated\":true}]\n"] {
                let products = try BuildProduct.parse(output: prefix + json + "\n2026-10-22 xcodebuild[9959] [MT] trailing diagnostic\n", derivedData: root, exists: { _ in true })
                #expect(products.map(\.name) == ["App [QA]"])
                #expect(products.map(\.bundleIdentifier) == ["fixture.app"])
                #expect(throws: BuildError.configuration) { try BuildProduct.parse(output: prefix + json, derivedData: root, exists: { _ in false }) }
                #expect(throws: BuildError.configuration) { try BuildProduct.parse(output: prefix + json, derivedData: URL(fileURLWithPath: "/private/tmp/foreign"), exists: { _ in true }) }
            }
        }
    }
    @Test(arguments: ["[MT] diagnostic only", "[{\"buildSettings\":{}", "[{broken JSON}]", "[{\"unrelated\":true}]", "[]"])
    func malformedSettingsOutputIsRejected(output: String) {
        #expect(throws: BuildError.catalogueResponse) { try BuildProduct.parse(output: output, derivedData: URL(fileURLWithPath: "/private/tmp/own"), exists: { _ in true }) }
    }
    @Test func oldHistoryAndPublicRequestsStayCompatible() throws {
        let record = BuildActivity(project: project, parameters: parameters, source: "fixture")
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        for field in ["stage", "products", "completedStages", "completedTestCount", "testCatalogue", "selectedProductID", "destinationName"] { json[field] = nil }
        let restored = try JSONDecoder().decode(BuildActivity.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(restored.parameters.intent == nil); #expect(restored.status == .queued)
        #expect(!BuildBridge.tools.contains("panel_build_control")); #expect(PanelBridge.appTools.contains("panel_build_control"))
    }
    @Test func progressUsesOnlyObservedUniqueSelectedCompletions() {
        var progress = BuildTestProgress()
        let ids = ["FixtureTests/Checkout/testOne()", "FixtureTests/Checkout/testTwo()"]
        #expect(progress.append("Test Case '-[FixtureTests.Checkout testOne]' pas", selected: ids) == 0)
        #expect(progress.append("sed (0.1 seconds).\nTest Case '-[FixtureTests.Checkout testOne]' passed\n", selected: ids) == 1)
        #expect(progress.append("Test Case '-[FixtureTests.Checkout testUnknown]' passed\n", selected: ids) == 1)
        #expect(progress.append("Test Case '-[FixtureTests.Checkout testTwo]' failed\n", selected: ids) == 2)
        var record = BuildActivity(project: project, parameters: parameters, source: "fixture"); record.status = .running
        #expect(record.progressFraction == nil)
    }
}
