import Foundation
import AppIntents

struct BeginRun: AppIntent {
    static var title: LocalizedStringResource { "Begin Run" }
    static var supportedModes: IntentModes { .background }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    @Parameter(title: "Shortcut name") var name: String
    static var parameterSummary: some ParameterSummary { Summary("Begin run of \(\.$name)") }
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let token = try await LocalLog.shared.begin(name)
        return .result(value: token)
    }
}

struct FinishRun: AppIntent {
    static var title: LocalizedStringResource { "Finish Run" }
    static var supportedModes: IntentModes { .background }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    @Parameter(title: "Begin Run result") var token: String
    static var parameterSummary: some ParameterSummary { Summary("Finish run \(\.$token)") }
    func perform() async throws -> some IntentResult {
        try await LocalLog.shared.finish(token)
        return .result()
    }
}

struct LogNote: AppIntent {
    static var title: LocalizedStringResource { "Log Note" }
    static var supportedModes: IntentModes { .background }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    @Parameter(title: "Message") var message: String
    @Parameter(title: "Shortcut name or Begin Run result") var source: String
    static var parameterSummary: some ParameterSummary {
        Summary("Log note \(\.$message) for \(\.$source)")
    }
    func perform() async throws -> some IntentResult {
        try await LocalLog.shared.write(.note, message, source)
        return .result()
    }
}

struct LogWarning: AppIntent {
    static var title: LocalizedStringResource { "Log Warning" }
    static var supportedModes: IntentModes { .background }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    @Parameter(title: "Message") var message: String
    @Parameter(title: "Shortcut name or Begin Run result") var source: String
    static var parameterSummary: some ParameterSummary {
        Summary("Log warning \(\.$message) for \(\.$source)")
    }
    func perform() async throws -> some IntentResult {
        try await LocalLog.shared.write(.warning, message, source)
        return .result()
    }
}

struct LogError: AppIntent {
    static var title: LocalizedStringResource { "Log Error" }
    static var supportedModes: IntentModes { .background }
    static var authenticationPolicy: IntentAuthenticationPolicy { .alwaysAllowed }
    @Parameter(title: "Message") var message: String
    @Parameter(title: "Shortcut name or Begin Run result") var source: String
    static var parameterSummary: some ParameterSummary {
        Summary("Log error \(\.$message) for \(\.$source)")
    }
    func perform() async throws -> some IntentResult {
        try await LocalLog.shared.write(.error, message, source)
        return .result()
    }
}
