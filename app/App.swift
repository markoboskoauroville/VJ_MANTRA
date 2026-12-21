// VJ Mantra (VJ2, app v1, 19.12.2026). Marko, 19.12.2026: "I want to control MilkDrop through my OXI E16 ... This is the thing I am
// going to use for music videos to create backgrounds." Strategy: claude-code hub briefs/2026-12-19-vj-mantra-strategy.md; the
// pages, the engine test and the reuse list: VJ_MANTRA_PRIVATE (README, ENGINE.md, REUSE.md, E16_PAGES.md).
// v1: the stage (butterchurn in a WKWebView, Stage.swift), sound in and through (Audio.swift), one preset playing, E16 page 1
// live both ways (E16Link.swift, Params.swift), the on-screen E16 in AAM's look (Views.swift), the API door on 127.0.0.1:8977
// (Api.swift), the update question at start (Updater.swift). Built by GitHub Actions only (build.sh), never on the Mac.
import SwiftUI
import AppKit

let VERSION = 25
let APP_NAME = "VJ Mantra"

@main
struct VJMantraApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        WindowGroup("VJ Mantra · v\(VERSION)") {
            MainView()                                              // v21: its minimum is what its docks need (Dock.minSize)
        }
        .defaultSize(width: 1440, height: 860)
        .windowStyle(.hiddenTitleBar)
        .commands { DockCommands(); LayoutCommands() }                                // v20: the Docks menu (Dock.swift)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        Heart.start()                                             // v16 debug layer: the heartbeat the door reads (Debug.swift)
        vlog("start", "\(APP_NAME) v\(VERSION) build \(Debug.build) pid \(ProcessInfo.processInfo.processIdentifier)")
        E16Theme.accent = { SkinStore.shared.skin.accent }
        E16Theme.dim = { SkinStore.shared.skin.dim }
        E16Hub.shared.start(app: APP_NAME)
        _ = VJ.shared
        _ = Stage.shared
        Api.shared.start()
        VideoRec.shared.listen()                                  // v8 RECORDER: the socket the stage sends its frames to
        CleanRender.shared.prepare()                              // v15: the clean take's socket (CleanRender.swift)
        // v11: the Launchkey's CoreMIDI client FIRST and on the main thread: CoreMIDI delivers its setup notices (plug, unplug) to the
        // run loop of the thread that made the process's first client; the E16 makes its client on a background queue (no run loop),
        // and with that one first a keyboard plugged in later was never seen (measured with a virtual Launchkey, v10)
        Launchkey.shared.start()                                  // v10: the Novation Launchkey Mini MK4 25 (Launchkey.swift)
        E16Link.shared.start()
        KnobMouse.shared.start()                                  // the wheel over an on-screen knob turns it (Marko 18:50)
        Ear.shared.start()                                        // v17: note, chord, key of what plays (Ear.swift, PitchChord.swift)
        Instrument.shared.feedOut = { x, n, rate, gain in Audio.shared.mixMine(x, n, rate: rate, gain: gain) }   // v18
        DispatchQueue.main.async { Audio.shared.startSaved(); Instrument.shared.startSaved() }       // after the window: the sound may ask for the microphone
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { Dock.shared.start() }   // v20: floating docks get their windows back
        Updater.checkAtStart()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ n: Notification) {
        vlog("quit", "\(APP_NAME) quits")
        Stage.shared.setLive(false)
        E16Link.shared.stop()
        Launchkey.shared.stop()                                   // back to standalone (9F 0C 00), as Shruti Box leaves it
        E16Hub.shared.releaseAtQuit()
        Audio.shared.stopAll()
        Instrument.shared.panic(); Instrument.shared.saveState()   // v18: no note left hanging, the plugin's state kept
    }
}
