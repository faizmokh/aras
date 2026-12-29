#if DEBUG
import AppKit
import CloudKit
import OutlineCore

/// Lets a script act as the user of a test run, by commands on standard
/// input. It is there only with `-TestFolder`, so never for a real outline.
///
///     add TEXT · child PARENT|TEXT · set OLD|NEW · done TEXT · delete TEXT
///     task TEXT|DAYS · fold TEXT · type TEXT · key CODE · today · zoom TEXT · scroll POINTS · undo · settings · dump · status · on · off · deletezone · quit
@MainActor
enum TestDriver {
    static func start(store: OutlineStore, sync: CloudSync) {
        guard CloudSetup.isTestRun else { return }
        store.undoManager.groupsByEvent = false
        Task {
            do {
                for try await line in FileHandle.standardInput.bytes.lines {
                    await run(line, store: store, sync: sync)
                }
            } catch {}
        }
    }

    private static func run(_ line: String, store: OutlineStore, sync: CloudSync) async {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let words = (parts.count > 1 ? parts[1] : "").split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        let first = words.first ?? ""
        let second = words.count > 1 ? words[1] : ""
        func find(_ text: String) -> UUID? { store.outline.allNodes.first { $0.text == text }?.id }

        // Commands do not come as events, which would each make an undo step.
        let isEdit = ["add", "child", "set", "done", "delete", "fill", "task", "fold", "type", "key", "note", "press"].contains(parts.first)
        if isEdit { store.undoManager.beginUndoGrouping() }
        defer { if isEdit { store.undoManager.endUndoGrouping() } }

        switch parts.first {
        case "add": store.update { _ = $0.insert(text: first) }
        case "child":
            let parent = find(first)
            store.update { _ = $0.insert(text: second, parent: parent) }
        case "set": if let id = find(first) { store.update { $0.setText(second, for: id) } }
        case "note": if let id = find(first) { store.update { $0.setNote(second, for: id) } }
        case "done": if let id = find(first) { store.update { $0.toggleCompleted(id) } }
        case "delete": if let id = find(first) { store.update { $0.delete(id) } }
        case "task":
            // Makes a row a task. With a number, it is due that many days from today.
            if let id = find(first) {
                let due = Int(second).flatMap { Calendar.current.date(byAdding: .day, value: $0, to: Calendar.current.startOfDay(for: .now)) }
                store.update { $0.setKind(.task, for: id); if let due { $0.setDueDate(due, for: id) } }
            }
        case "fold": if let id = find(first) { store.update { $0.toggleCollapsed(id) } }
        case "type":
            // Types into whatever has the caret, as the keyboard would.
            let window = NSApp.windows.first { $0.firstResponder is NSTextView }
            if let text = window?.firstResponder as? NSTextView { text.insertText(first, replacementRange: text.selectedRange()) } else { say("no caret") }
        case "key":
            // Presses the key with this key code, with no modifiers.
            let window = NSApp.windows.first { $0.firstResponder is NSTextView }
            if let window, let code = UInt16(first), let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: code == 36 ? "\r" : "", charactersIgnoringModifiers: code == 36 ? "\r" : "", isARepeat: false, keyCode: code
            ) { window.firstResponder?.keyDown(with: event) } else { say("no caret") }
        case "filter": store.applyFilter(first)
        case "today": store.toggleToday()
        case "zoom": store.zoomRootID = find(first)
        case "scroll":
            // Scrolls the outline down by this many points.
            func find(_ view: NSView) -> NSScrollView? {
                if let scroll = view as? NSScrollView, scroll.documentView is NSTableView { return scroll }
                for sub in view.subviews { if let hit = find(sub) { return hit } }
                return nil
            }
            if let scroll = NSApp.windows.lazy.compactMap({ $0.contentView.flatMap(find) }).first {
                let clip = scroll.contentView
                clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY + (Double(first) ?? 0)))
                scroll.reflectScrolledClipView(clip)
            } else { say("no outline") }
        case "undo": store.undoManager.undo()
        case "on": sync.turnOn()
        case "off": sync.turnOff()
        case "sync": sync.syncNow()
        case "status": say("status \(sync.status)")
        case "dump":
            say("dump \(store.outline.count) rows")
            func walk(_ parent: UUID?, _ indent: String) {
                for node in store.outline.children(of: parent) {
                    say("| \(indent)\(node.isCompleted ? "x " : "")\(node.text)")
                    walk(node.id, indent + "  ")
                }
            }
            if store.outline.count <= 60 { walk(nil, "") }
        case "fill":
            store.update { outline in
                for number in 0..<(Int(first) ?? 0) { outline.insert(text: "filler \(number)") }
            }
        case "deletezone":
            // Never the zone that holds a real outline.
            guard CloudSetup.zoneID.zoneName != "Outline" else { return say("refused") }
            do {
                _ = try await CKContainer(identifier: CloudSetup.containerID).privateCloudDatabase
                    .deleteRecordZone(withID: CloudSetup.zoneID)
                say("zone deleted")
            } catch {
                say("zone not deleted: \(error)")
            }
        case "press":
            func find(_ view: NSView) -> NSButton? {
                if let button = view as? NSButton, "\(button.accessibilityLabel() ?? "") \(button.title) \(button.toolTip ?? "")".contains(first) { return button }
                for sub in view.subviews { if let hit = find(sub) { return hit } }
                return nil
            }
            for window in NSApp.windows { if let root = window.contentView?.superview, let hit = find(root) { hit.performClick(nil); return say("pressed") } }
            say("no button")
        case "shot":
            for window in NSApp.windows where window.isVisible {
                guard let view = window.contentView?.superview ?? window.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) { say("PNG " + png.base64EncodedString()) }
            }
        case "clean":
            let database = CKContainer(identifier: CloudSetup.containerID).privateCloudDatabase
            do {
                let zones = try await database.allRecordZones().map(\.zoneID)
                say("zones \(zones.map(\.zoneName))")
                for zone in zones where zone.zoneName.hasPrefix("Trial") { _ = try await database.deleteRecordZone(withID: zone) }
                say("zones left \(try await database.allRecordZones().map(\.zoneID.zoneName))")
            } catch { say("clean failed \(error)") }
            let domain = Bundle.main.bundleIdentifier!
            say("saved setting \(String(describing: UserDefaults.standard.persistentDomain(forName: domain)?["SyncWithICloud"]))")
            UserDefaults.standard.removeObject(forKey: "SyncWithICloud")
            say("saved setting now \(String(describing: UserDefaults.standard.persistentDomain(forName: domain)?["SyncWithICloud"]))")
            let files = FileManager.default
            let names = (try? files.contentsOfDirectory(atPath: URL.applicationSupportDirectory.path)) ?? []
            say("folders \(names)")
            for name in names where name.wholeMatch(of: /Mac[ABCUS]\d*(t\w)?/) != nil {
                try? files.removeItem(at: URL.applicationSupportDirectory.appending(path: name))
            }
            say("folders left \((try? files.contentsOfDirectory(atPath: URL.applicationSupportDirectory.path)) ?? [])")
        case "settings":
            // Only the menu item knows how to open the window.
            let item = NSApp.mainMenu?.items.first?.submenu?.items.first { $0.title.hasPrefix("Settings") }
            if let item, let action = item.action { NSApp.sendAction(action, to: item.target, from: item) } else { say("no settings item") }
        case "windows": for window in NSApp.windows where window.isVisible { say("WINDOW \(window.windowNumber) \(window.title)") }
        case "quit": NSApp.terminate(nil)
        default: say("what? \(line)")
        }
    }

    private static func say(_ text: String) {
        print(text)
        fflush(stdout)
    }
}
#endif
