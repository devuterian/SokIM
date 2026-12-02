import QuartzCore
import Carbon.HIToolbox

/** CGEvent 탭 콜백은 self를 못 쓰므로, Caps Lock down/up 쌍을 여기 둔다. */
private var capsLockTapDown = false
private var capsLockHIDHandledAt: CFTimeInterval?
private var clearingStuckCapsLock = false

/** 원격 제어 앱이 넣은 오른쪽 ⌘·⌥의 눌림 상태. down에서 한 번만 전환한다. */
private var remoteRotateKeyDown: Set<Int64> = []

/** 원격 왼쪽 ⌥+Tab을 ⌘+Tab으로 바꾸는 중인지. 왼쪽 ⌥를 뗄 때 ⌘도 뗀다. */
private var remoteAltTabActive = false

/**
 원격 제어 앱이 넣은 왼쪽 ⌥+Tab → ⌘+Tab. 처리했으면 바꾼 이벤트를, 상관없으면 nil을 돌려준다.
 ⌘ 눌림·뗌은 탭 위치에 직접 넣어서 앱 전환기가 ⌘를 누른 채로 보게 한다.
 */
private func remapRemoteAltTab(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, keycode: Int64) -> Unmanaged<CGEvent>? {
    guard Preferences.remoteAltTab else { return nil }
    let pid = event.getIntegerValueField(.eventSourceUnixProcessID)
    guard pid != 0 && pid != Int64(getpid()) else { return nil }
    let raw = event.flags.rawValue
    let leftAlt = UInt64(NX_DEVICELALTKEYMASK)
    let altMask = UInt64(NX_ALTERNATEMASK)
    let cmdFlags = UInt64(NX_COMMANDMASK) | UInt64(NX_DEVICELCMDKEYMASK)

    func postCommand(down: Bool) {
        guard let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Command), keyDown: down) else { return }
        e.type = .flagsChanged
        e.flags = CGEventFlags(rawValue: down ? cmdFlags | (raw & UInt64(NX_SHIFTMASK | NX_DEVICELSHIFTKEYMASK)) : 0)
        e.tapPostEvent(proxy)
    }
    func asCommand(_ e: CGEvent) -> Unmanaged<CGEvent> {
        var f = e.flags.rawValue & ~(altMask | leftAlt)
        f |= cmdFlags
        e.flags = CGEventFlags(rawValue: f)
        return Unmanaged.passUnretained(e)
    }

    switch type {
    case .keyDown where keycode == Int64(kVK_Tab):
        let leftAltOnly = raw & leftAlt != 0 && raw & UInt64(NX_DEVICERALTKEYMASK) == 0 && raw & UInt64(NX_COMMANDMASK) == 0
        if leftAltOnly {
            if !remoteAltTabActive {
                remoteAltTabActive = true
                notice("원격 ⌥+Tab → ⌘+Tab (pid \(pid))")
                postCommand(down: true)
            }
            return asCommand(event)
        }
        if remoteAltTabActive && raw & altMask == 0 {
            // ⌥ 뗌을 놓쳤으면 여기서 마무리
            remoteAltTabActive = false
            postCommand(down: false)
        }
        return nil
    case .keyUp where keycode == Int64(kVK_Tab):
        return remoteAltTabActive ? asCommand(event) : nil
    case .flagsChanged where keycode == Int64(kVK_Option):
        if remoteAltTabActive && raw & leftAlt == 0 {
            remoteAltTabActive = false
            postCommand(down: false)
        }
        return nil
    default:
        return nil
    }
}

/** 탭이 꺼졌다 다시 켜질 때 원격 키 상태를 비운다. ⌥ 뗌을 놓쳤으면 ⌘ 뗌도 보낸다. */
func resetRemoteKeyState() {
    if remoteAltTabActive,
       let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Command), keyDown: false) {
        e.type = .flagsChanged
        e.flags = CGEventFlags(rawValue: 0)
        e.post(tap: .cghidEventTap)
    }
    remoteAltTabActive = false
    remoteRotateKeyDown.removeAll()
}

func resetCapsLockTapDown() {
    capsLockTapDown = false
}

/** HID가 먼저 처리한 Caps Lock down을 뒤늦은 CGEvent가 다시 전환하지 않게 한다. */
func markCapsLockHandledByHID() {
    capsLockHIDHandledAt = CACurrentMediaTime()
}

private func consumeCapsLockHandledByHID() -> Bool {
    guard let handledAt = capsLockHIDHandledAt else { return false }
    capsLockHIDHandledAt = nil

    // 물리 Caps Lock은 현재 환경에서 CGEvent가 HID보다 약 80ms 늦게 온다.
    return CACurrentMediaTime() - handledAt <= 0.25
}

/** 한/A용 Caps Lock이 OS 대문자 잠금으로 남는 것을 막는다. */
private func stripAndClearCapsLock(_ event: CGEvent) {
    if event.flags.contains(.maskAlphaShift) {
        var flags = event.flags
        flags.remove(.maskAlphaShift)
        event.flags = flags
        if !clearingStuckCapsLock {
            clearingStuckCapsLock = true
            setKeyboardCapsLock(enabled: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(200)) {
                clearingStuckCapsLock = false
            }
        }
    }
}

enum HotKeyMonitorError: Error, CustomStringConvertible {
    case axProcessNotTrusted
    case failedToCreateTap
    case failedToEnableTap
    case failedToCreateSource
    case failedToInstall(OSStatus)
    case failedToRegister(OSStatus)

    var description: String {
        switch self {
        case .axProcessNotTrusted:
            "손쉬운 사용 권한을 허용해 주세요."
        case .failedToCreateTap:
            "알 수 없는 오류가 발생했습니다. (tapCreate)"
        case .failedToEnableTap:
            "알 수 없는 오류가 발생했습니다. (tapEnable)"
        case .failedToCreateSource:
            "알 수 없는 오류가 발생했습니다. (source)"
        case .failedToInstall(let err):
            "알 수 없는 오류가 발생했습니다. (install, \(err))"
        case .failedToRegister(let err):
            "알 수 없는 오류가 발생했습니다. (register, \(err))"
        }
    }
}

/**
 단축키 모니터링 및 사용자의 한/A 전환키 조합을 시스템에 등록
 - ``ClickMonitor``
 */
class HotKeyMonitor {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    var isTapEnabled: Bool {
        guard let tap else { return false }
        return CGEvent.tapIsEnabled(tap: tap)
    }

    private var eventHandlerRef: EventHandlerRef?
    private var eventHotKeyRefs: [EventHotKeyRef] = []

    func start() throws {
        debug()

        try startCGEvent()
        try startCarbonEvent()
    }

    private func startCGEvent() throws {
        debug()
        resetRemoteKeyState()

        if tap != nil || source != nil {
            warning("초기화된 tap 또는 source가 이미 있음")
            return
        }

        let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(
                1 << CGEventType.keyDown.rawValue
                | 1 << CGEventType.keyUp.rawValue
                | 1 << CGEventType.flagsChanged.rawValue
            ),
            callback: { proxy, type, event, _ in
                debug("\(type) \(event.flags)")
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    appDelegate()?.restartMonitors(nil)
                    return Unmanaged.passUnretained(event)
                }

                // scrcpy가 맨 앞이면 한/A 키를 포함해 키를 그대로 통과시킨다.
                // 폰 조작 앱(Flip5 Control)이 오른쪽 ⌘로 폰의 한/영을 전환하는데, 속이 탭 순서상 앞에 있으면 그 키를 먼저 삼킨다.
                if appDelegate()?.isFrontmostScrcpy() == true {
                    return Unmanaged.passUnretained(event)
                }

                // 원격 왼쪽 ⌥+Tab → ⌘+Tab. keyUp은 이것 때문에만 받으니 나머지는 그대로 보낸다.
                let altTabKeycode = event.getIntegerValueField(.keyboardEventKeycode)
                if let remapped = remapRemoteAltTab(proxy, type, event, keycode: altTabKeycode) {
                    return remapped
                }
                if type == .keyUp {
                    return Unmanaged.passUnretained(event)
                }

                // 한/A 단축키가 Caps Lock이면 현재 IME와 무관하게 OS 대문자 잠금을 끈다.
                // ABC에 머문 채 누르면 속이 가로채지 못해 영어가 대문자로만 남는다.
                if Preferences.rotateShortcuts.contains(.capsLock) {
                    stripAndClearCapsLock(event)
                }

                let keycode = event.getIntegerValueField(.keyboardEventKeycode)
                if Preferences.rotateShortcuts.contains(.capsLock)
                    && keycode == Int64(kVK_CapsLock) {
                    // Caps Lock down/up이 쌍으로 온다. 한/A는 down에서만 전환하고, OS 대소문자는 흡수한다.
                    if !capsLockTapDown {
                        capsLockTapDown = true
                        if consumeCapsLockHandledByHID() {
                            notice("Caps Lock down → HID already handled")
                        } else if isSokIMCurrentInputSource() {
                            notice("Caps Lock down → 한/A")
                            appDelegate()?.rotateFromShortcut()
                        } else {
                            notice("Caps Lock down → 속 한글")
                            appDelegate()?.selectSokIMHangulFromShortcut()
                        }
                    } else {
                        capsLockTapDown = false
                        notice("Caps Lock up")
                        appDelegate()?.inputMonitor.cancelCapsLockHoldTimer()
                    }
                    setKeyboardCapsLock(enabled: false)
                    return nil
                }

                // 채팅 키 이름 없이, ABC에 남은 게임에서 키가 하나 떨어지면 속을 되돌린다.
                if type == .keyDown && !isSokIMCurrentInputSource() {
                    appDelegate()?.scheduleRawKoreanIMERecover()
                }

                let flags = Int32(event.flags.rawValue)
                let isRightCommand = (flags & NX_COMMANDMASK != 0) && (flags & NX_DEVICERCMDKEYMASK != 0)
                let isRightOption = (flags & NX_ALTERNATEMASK != 0) && (flags & NX_DEVICERALTKEYMASK != 0)
                debug("isRightCommand: \(isRightCommand), isRightOption: \(isRightOption)")

                // 원격 제어 앱(StarDesk 등)은 키를 CGEventPost로 넣어서 HID 입력 모니터에 안 잡힌다.
                // 하드웨어 키는 sourcePID가 0이고, 원격 앱이 넣은 키는 그 앱의 pid가 실린다.
                let sourcePID = event.getIntegerValueField(.eventSourceUnixProcessID)
                let isRemote = sourcePID != 0 && sourcePID != Int64(getpid())
                // 다른 앱이 보안 입력을 놓지 않으면 HID 입력 모니터가 막혀서 맥 키보드의 오른쪽 ⌘·⌥도 여기서 전환한다.
                // 이 탭에는 보안 입력 중에도 flagsChanged가 들어온다 (macOS 27.2에서 확인).
                let isHIDBlocked = IsSecureEventInputEnabled()
                let remoteRightOptionIsRotate = (isRemote
                    && (Preferences.remoteRightOption || Preferences.rotateShortcuts.contains(.rightOption)))
                    || (isHIDBlocked && Preferences.rotateShortcuts.contains(.rightOption))
                let remoteRightCommandIsRotate = (isRemote || isHIDBlocked)
                    && Preferences.rotateShortcuts.contains(.rightCommand)

                // 원격 오른쪽 ⌥(Windows 오른쪽 Alt)·⌘: HID 대신 여기서 눌릴 때 한 번 한/A 전환
                if type == .flagsChanged
                    && ((keycode == Int64(kVK_RightOption) && remoteRightOptionIsRotate)
                        || (keycode == Int64(kVK_RightCommand) && remoteRightCommandIsRotate)) {
                    var isDown = keycode == Int64(kVK_RightOption) ? isRightOption : isRightCommand
                    // Parsec 등 일부 원격 앱은 수식키 눌림·뗌을 플래그 없이(0) 넣는다 → 번갈아 센다
                    let modMask = Int32(NX_ALTERNATEMASK | NX_COMMANDMASK | NX_DEVICERALTKEYMASK | NX_DEVICERCMDKEYMASK)
                    if isRemote && flags & modMask == 0 {
                        isDown = !remoteRotateKeyDown.contains(keycode)
                    }
                    if isDown && !remoteRotateKeyDown.contains(keycode) {
                        remoteRotateKeyDown.insert(keycode)
                        if isSokIMCurrentInputSource() {
                            notice("탭 키 \(keycode) down → 한/A (pid \(sourcePID), 보안 입력 \(isHIDBlocked))")
                            appDelegate()?.rotateFromShortcut()
                        }
                    } else if !isDown {
                        remoteRotateKeyDown.remove(keycode)
                    }
                }

                let stripRightCommand = Preferences.rotateShortcuts.contains(.rightCommand) && isRightCommand
                let stripRightOption = (Preferences.rotateShortcuts.contains(.rightOption) || remoteRightOptionIsRotate)
                    && isRightOption

                // 한/A 키(오른쪽 Command·Option)의 눌림 변화는 앱에 보내지 않는다.
                if type == .flagsChanged {
                    if stripRightCommand || stripRightOption {
                        debug("한/A 키 modifier 무시")
                        return nil
                    }
                    return Unmanaged.passUnretained(event)
                }

                // 한/A 키를 떼기 전에 다음 글자가 눌린 경우: 버리지 않고 한/A 키 modifier만 빼서 글자로 보낸다.
                // 단축키로는 쓰이지 않으므로 의도하지 않은 단축키 실행(#5)도 여전히 막힌다.
                if stripRightCommand || stripRightOption {
                    var stripped = event.flags.rawValue
                    if stripRightCommand {
                        stripped &= ~UInt64(NX_DEVICERCMDKEYMASK)
                        if stripped & UInt64(NX_DEVICELCMDKEYMASK) == 0 {
                            stripped &= ~UInt64(NX_COMMANDMASK)
                        }
                    }
                    if stripRightOption {
                        stripped &= ~UInt64(NX_DEVICERALTKEYMASK)
                        if stripped & UInt64(NX_DEVICELALTKEYMASK) == 0 {
                            stripped &= ~UInt64(NX_ALTERNATEMASK)
                        }
                    }
                    event.flags = CGEventFlags(rawValue: stripped)
                    debug("한/A 키 modifier 제거 후 통과")
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: nil
        )
        guard let tap else {
            warning("CGEvent.tapCreate 실패")
            if AXIsProcessTrusted() {
                throw HotKeyMonitorError.failedToCreateTap
            } else {
                throw HotKeyMonitorError.axProcessNotTrusted
            }
        }
        self.tap = tap

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        guard let source else {
            warning("CFMachPortCreateRunLoopSource 실패")
            throw HotKeyMonitorError.failedToCreateSource
        }
        self.source = source

        // 메뉴가 열린 동안(eventTracking)에도 탭이 돌아야 키 입력이 멈추지 않음
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        if !CGEvent.tapIsEnabled(tap: tap) {
            warning("CGEvent.tapEnable 실패")
            throw HotKeyMonitorError.failedToEnableTap
        }

        debug("CGEvent.tapEnable 성공")
    }

    private func startCarbonEvent() throws {
        debug()

        if eventHandlerRef != nil || eventHotKeyRefs.count > 0 {
            warning("초기화된 eventHandlerRef 또는 eventHotKeyRef가 이미 있음")
            return
        }

        /** eventHandlerRef */

        var eventHandlerRef: EventHandlerRef?
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let err1 = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, _ in
                debug()
                return noErr
            },
            1,
            &eventSpec,
            nil,
            &eventHandlerRef
        )
        debug("InstallEventHandler 성공")
        if err1 != 0 {
            warning("InstallEventHandler 실패: \(err1)")
            throw HotKeyMonitorError.failedToInstall(err1)
        }
        self.eventHandlerRef = eventHandlerRef

        /** eventHotKeyRef */

        try Preferences.rotateShortcuts.forEach {
            var eventHotKeyRef: EventHotKeyRef?
            let code: UInt32
            let modifiers: UInt32

            switch $0 {
            case .capsLock:
                debug("HotKey 해당 없음")
                return
            case .rightCommand:
                debug("HotKey 해당 없음")
                return
            case .rightOption:
                debug("HotKey 해당 없음")
                return
            case .commandSpace:
                code = UInt32(kVK_Space)
                modifiers = UInt32(cmdKey)
            case .shiftSpace:
                code = UInt32(kVK_Space)
                modifiers = UInt32(shiftKey)
            case .controlSpace:
                code = UInt32(kVK_Space)
                modifiers = UInt32(controlKey)
            }

            let err2 = RegisterEventHotKey(
                code,
                modifiers,
                EventHotKeyID(signature: 0, id: 0),
                GetApplicationEventTarget(),
                0,
                &eventHotKeyRef
            )
            debug("RegisterEventHotKey 성공: \($0)")
            if err2 != 0 {
                warning("RegisterEventHotKey 실패: \(err2)")
                throw HotKeyMonitorError.failedToRegister(err2)
            }
            eventHotKeyRefs.append(eventHotKeyRef!)
        }
    }

    func stop() {
        stopCGEvent()
        stopCarbonEvent()
    }

    private func stopCGEvent() {
        debug()

        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            self.tap = nil
        } else {
            notice("초기화된 tap이 없음")
        }

        if let source {
            CFRunLoopSourceInvalidate(source)
            self.source = nil
        } else {
            notice("초기화된 source가 없음")
        }
    }

    private func stopCarbonEvent() {
        debug()

        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            debug("RemoveEventHandler 성공")
            self.eventHandlerRef = nil
        } else {
            notice("초기화된 eventHandlerRef가 없음")
        }

        if eventHotKeyRefs.count > 0 {
            eventHotKeyRefs.forEach {
                UnregisterEventHotKey($0)
                debug("UnregisterEventHotKey 성공")
            }
            eventHotKeyRefs = []
        } else {
            notice("초기화된 eventHotKeyRef가 없음")
        }
    }
}
