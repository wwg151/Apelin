@testable import ApelinAgentWorker
import enum ApelinProtocol.AgentToolName
import Foundation
import KWWKAI
import Testing

/// The device passcode (owner, 2026-11-21): the user saves it under Settings ▸
/// Permission Mode ▸ Let the Agent Unlock the Device, and the agent gets past
/// the lock screen with `press_button` `unlock`, never by asking for the
/// passcode, typing it or running icli's own passcode command, which would
/// spend an attempt Apelin's checks do not see. The unlock is a UI action like
/// the rest: Strict asks, and so does Ask Before Using the Screen, in every
/// mode, while with that switch off the unlock switch is what lets it through.
@Suite("The agent's unlock")
struct DeviceUnlockPromptTests {
    @Test
    func `press_button takes unlock`() throws {
        #expect(try ToolRunner.uiAction(["action": "press_button", "button": "unlock"]) == .pressButton("unlock"))
    }

    @Test
    func `the prompt, the tool and the skill send the agent to unlock and keep it off the passcode`() throws {
        let home = try TemporaryHome()
        defer { home.remove() }
        let prompt = Self.words(SystemPrompt.make(project: home.project, projectRoot: home.projectURL.path, skills: []))
        #expect(prompt.contains("To get past the lock screen, press unlock with apelin_screen_interact, which uses the passcode the user saved and tested in Apelin's Settings; when <system-state> says unlocking the screen is off, or the unlock is refused, ask the user to unlock the device, or to turn on Let the Agent Unlock the Device in Settings ▸ Permission Mode. Never guess a passcode, ask for one in the conversation or type one, and never run icli device passcode."))

        let tool = AgentToolName.screenInteract.summary
        #expect(tool.contains("To get past the lock screen press unlock, which uses the passcode the user saved and tested in Apelin's Settings"))
        #expect(tool.contains("when <system-state> says unlocking the screen is off, ask the user to unlock the device instead"))
        #expect(tool.contains("Never ask for, read or type the passcode, and never run icli device passcode."))

        let icli = Self.words(try #require(BuiltInSkills.all.first { $0.name == "apelin-icli" }).body)
        #expect(icli.contains("`press_button` `unlock` wakes the device, unlocks it with the passcode the user saved and tested under Settings ▸ Permission Mode ▸ Let the Agent Unlock the Device when it is locked, and goes to the Home Screen"))
        #expect(icli.contains("Apelin tries the saved passcode once, only while the device has no failed passcode attempt on record, and removes it when it is rejected."))
        #expect(icli.contains("never press unlock again to retry a rejection. Never ask for, read or type a passcode, in the conversation or on the screen, and never run `icli device passcode`"))
    }

    private static func words(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
