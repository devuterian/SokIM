import Cocoa
import Carbon.HIToolbox

// 실제 앱, HID 장치, 메뉴 막대를 띄우지 않고 State에 키 입력을 전달한다.
enum InputType { case keyDown, keyUp }
struct Input {
    let usage: UInt32
    let type: InputType
}

final class TestDelegate {
    var inputEngine: Engine.Type = TwoSetEngine.self
    let isIMEActive = false
    var statusBar: TestDelegate { self }
    func setEngine(_ engine: Engine.Type) {}
    func restartMonitors(_ notification: Notification?) {}
}

private let delegate = TestDelegate()
func appDelegate() -> TestDelegate? { delegate }

@main
enum Regression {
    static func main() {
        // 이 프로세스에서만 설정값을 덮어쓴다. 저장된 사용자 설정은 바꾸지 않는다.
        let mode = CommandLine.arguments.last
        var keys = ["ShiftSpace", "RightCommand", "KeyCode:79", "ShiftSpace", "KeyCode:-1", "KeyCode:65536", "unknown"]
        if mode == "empty" { keys = [] }
        if mode == "corrupt" { keys = ["unknown", "KeyCode:-1"] }
        UserDefaults.standard.setVolatileDomain([
            "Debug": false, "GraveOverWon": mode != "empty",
            "RotateShortcuts": keys, "RotateShortcut": "RightOption"
        ], forName: UserDefaults.argumentDomain)

        var failures = 0
        func check(_ name: String, _ passed: Bool) {
            print(passed ? "PASS" : "FAIL", name)
            if !passed { failures += 1 }
        }

        if mode == "empty" {
            check("빈 목록과 원화 키 기본값", Preferences.rotateKeys.isEmpty && graveKey(expected: "₩"))
        } else if mode == "corrupt" {
            check("구버전 전환키 복구", Preferences.rotateKeys == [.shortcut(.rightOption)])
        } else {
            check("전환키 복구", Preferences.rotateKeys == [
                .shortcut(.shiftSpace), .shortcut(.rightCommand), .keyCode(kVK_F18)
            ])
            check("원화 키 설정", graveKey(expected: "`"))
            check("여러 보조 키와 스페이스", spaceShortcuts())
            check("단축키 중복 전환 방지", shortcutReplay())
            check("분리된 받침 이동", TwoSetEngine.combineChars("가\u{11A8}", "ㅏ") == "가가")
            check("한글 문자 범위", hangulRanges())
            check("두벌식과 영문 조합", commonCases())
            check("완전 분해형과 부호 보존", TwoSetEngine.backspaceComposing("\u{1100}\u{1161}\u{11A8}") == "가"
                && TwoSetEngine.combineChars("가\u{301}", "ㄴ") == "가\u{301}ㄴ")
        }
        if failures != 0 { exit(1) }
    }

    static func graveKey(expected: Character) -> Bool {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                    timestamp: 0, windowNumber: 0, context: nil, characters: "`",
                                    charactersIgnoringModifiers: "`", isARepeat: false, keyCode: UInt16(kVK_ANSI_Grave))!
        var state = State(engine: TwoSetEngine.self)
        state.next(Input(usage: 0x35, type: .keyDown))
        return state.composed == String(expected) && TwoSetEngine.eventToTuple(event)?.char == expected
    }

    static func spaceShortcuts() -> Bool {
        func engine(after modifiers: [ModifierUsage]) -> Engine.Type {
            var state = State(engine: TwoSetEngine.self)
            for key in modifiers { state.next(Input(usage: key.rawValue, type: .keyDown)) }
            state.next(Input(usage: SpecialUsage.space.rawValue, type: .keyDown))
            return state.engine
        }
        return engine(after: [.leftShift]) == QwertyEngine.self
            && engine(after: [.leftShift, .leftCommand]) == TwoSetEngine.self
            && engine(after: [.rightControl, .rightShift]) == TwoSetEngine.self
            && engine(after: [.leftOption, .leftShift]) == TwoSetEngine.self
    }

    static func shortcutReplay() -> Bool {
        var state = State(engine: TwoSetEngine.self)
        state.rotateFromShortcut()
        state.next(Input(usage: ModifierUsage.leftShift.rawValue, type: .keyDown))
        let space = Input(usage: SpecialUsage.space.rawValue, type: .keyDown)
        state.next(space)
        guard state.engine == QwertyEngine.self else { return false }
        state.next(Input(usage: space.usage, type: .keyUp))
        state.next(space)
        return state.engine == TwoSetEngine.self
    }

    static func hangulRanges() -> Bool {
        ["한", "ᄒ", "ㄱ", "\u{A960}", "\u{D7B0}", "\u{D7FB}", "\u{FFA1}"].allSatisfy(containsHangul)
            && !["", "A", "🙂", "\u{3130}", "\u{D7A4}", "\u{FFBF}"].contains(where: containsHangul)
    }

    static func commonCases() -> Bool {
        TwoSetEngine.combineChars("갑", "ㅅ") == "값"
            && TwoSetEngine.combineChars("값", "ㅏ") == "갑사"
            && TwoSetEngine.combineChars("고", "ㅏ") == "과"
            && TwoSetEngine.backspaceComposing("값") == "갑"
            && TwoSetEngine.backspaceComposing("과") == "고"
            && QwertyEngine.combineChars("´", "j") == "j\u{301}"
            && QwertyEngine.backspaceComposing("é") == "´"
    }
}
