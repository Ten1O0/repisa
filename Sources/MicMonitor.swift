// Avisa cuando alguna app empieza o deja de usar el micrófono (lo mismo que enciende el punto naranja de macOS).
//
// Core Audio expone cada proceso que usa audio como un objeto con `kAudioProcessPropertyIsRunningInput`. Se
// escuchan los cambios de esa propiedad y de la lista de procesos: no hay temporizadores ni consumo en reposo.

import CoreAudio
import Foundation

@MainActor final class MicMonitor {
    private(set) var active = false
    private let onChange: (Bool) -> Void
    private var processes: [AudioObjectID] = []
    private var listListener: AudioObjectPropertyListenerBlock?
    private var inputListener: AudioObjectPropertyListenerBlock?

    init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        guard #available(macOS 14.2, *) else { return }
        let list: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
        let input: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        listListener = list
        inputListener = input
        var address = Self.address(kAudioHardwarePropertyProcessObjectList)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, list)
        rebuild()
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private func rebuild() {
        guard #available(macOS 14.2, *), let inputListener else { return }
        var address = Self.address(kAudioProcessPropertyIsRunningInput)
        for p in processes { AudioObjectRemovePropertyListenerBlock(p, &address, .main, inputListener) }
        processes = Self.processObjects()
        for p in processes { AudioObjectAddPropertyListenerBlock(p, &address, .main, inputListener) }
        refresh()
    }

    private func refresh() {
        guard #available(macOS 14.2, *) else { return }
        let now = processes.contains { Self.isRunningInput($0) }
        guard now != active else { return }
        active = now
        onChange(now)
    }

    @available(macOS 14.2, *)
    private static func processObjects() -> [AudioObjectID] {
        var address = address(kAudioHardwarePropertyProcessObjectList)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    @available(macOS 14.2, *)
    private static func isRunningInput(_ process: AudioObjectID) -> Bool {
        var address = address(kAudioProcessPropertyIsRunningInput)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr && value != 0
    }
}
