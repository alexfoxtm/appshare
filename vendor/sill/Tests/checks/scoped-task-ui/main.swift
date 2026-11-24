import ApplicationServices
import Foundation

@MainActor
final class Fixture {
    let app = 1, root = 2, close = 3, sheet = 4, save = 5, cancel = 6
    let sibling = 7, foreign = 8, otherSheet = 9, otherSave = 10, menuBar = 11, apple = 12, file = 13
    var attributes: [Int: [String: Any]] = [:]
    var children: [Int: [Int]] = [:]
    var pressed: [Int] = []
    var reads: [Int] = []

    init() {
        attributes[app] = [kAXMenuBarAttribute: menuBar]
        attributes[root] = [kAXCloseButtonAttribute: close]
        attributes[close] = [kAXRoleAttribute: kAXButtonRole, kAXSubroleAttribute: kAXCloseButtonSubrole,
                             kAXParentAttribute: root, kAXEnabledAttribute: true]
        attributes[sheet] = [kAXRoleAttribute: kAXSheetRole, kAXParentAttribute: root,
                             kAXDefaultButtonAttribute: save, kAXCancelButtonAttribute: cancel]
        attributes[save] = button("Save", under: sheet)
        attributes[cancel] = button("Cancel", under: sheet)
        attributes[otherSheet] = [kAXRoleAttribute: kAXSheetRole, kAXParentAttribute: sibling,
                                  kAXDefaultButtonAttribute: otherSave]
        attributes[otherSave] = button("Save", under: otherSheet)
        attributes[file] = [kAXTitleAttribute: "File"]
        children[root] = [close]
        children[sheet] = [save, cancel]
        children[otherSheet] = [otherSave]
        children[menuBar] = [apple, file]
    }

    func surface() -> ScopedTaskSurface<Int> {
        ScopedTaskSurface(window: root, app: app, owner: 100, appName: "Disposable Editor",
                          accessibility: .init(owner: { $0 == self.foreign ? 200 : 100 },
                                               attribute: { id, name in
            self.reads.append(id)
            return self.attributes[id]?[name]
        }, children: { self.children[$0] }, press: { id in
            self.pressed.append(id)
            if id == self.close { self.children[self.root] = [self.close, self.sheet] }
            if id == self.save { self.children[self.root] = [self.close] }
            return true
        }))
    }

    private func button(_ title: String, under parent: Int) -> [String: Any] {
        [kAXRoleAttribute: kAXButtonRole, kAXTitleAttribute: title,
         kAXParentAttribute: parent, kAXEnabledAttribute: true]
    }
}

func message(_ kind: StreamMessageKind, _ value: some Encodable) -> StreamMessage {
    StreamMessage(kind: kind, timestamp: 0, isKeyframe: false, payload: Wire.encode(value))
}

@MainActor
func fetch(_ item: MacMenuItem, surface: ScopedTaskSurface<Int>, version: Int?, now: Double) -> MacMenu {
    surface.receive(message(.fetchMenu, FetchMenu(version: version, id: item.id, title: item.title, token: 2)),
                    now: now, allowsAction: { false })!
}

@MainActor
func press(_ item: MacMenuItem, surface: ScopedTaskSurface<Int>, version: Int?, token: Int, allowed: Bool = true) -> MacMenu? {
    surface.receive(message(.pressMenuItem, PressMenuItem(version: version, id: item.id, title: item.title, token: token)),
                    now: Double(token), allowsAction: { allowed })
}

await MainActor.run {
    let fixture = Fixture()
    let surface = fixture.surface()
    let top = surface.subscribe()
    precondition(top.app == "Disposable Editor")
    precondition(top.menus?.map(\.title) == ["Shared Window", "File"])
    let appMenu = fetch(top.menus![1], surface: surface, version: top.version, now: 1)
    precondition(appMenu.items?.isEmpty == true)
    let close = fetch(top.menus![0], surface: surface, version: top.version, now: 2).items![0]
    precondition(press(close, surface: surface, version: top.version, token: 3)?.pressed == true)
    let dialog = surface.refresh()!
    precondition(dialog.menus?.map(\.title) == ["Dialog"])
    let actions = fetch(dialog.menus![0], surface: surface, version: dialog.version, now: 4).items!
    precondition(actions.map(\.title) == ["Save", "Cancel"])
    precondition(press(actions[0], surface: surface, version: dialog.version, token: 5)?.pressed == true)
    precondition(fixture.pressed == [fixture.close, fixture.save])
    precondition(surface.refresh()?.menus?.map(\.title) == ["Shared Window", "File"])
    print("scoped-task-ui: exact window close and attached save/cancel flow passed")
}

await MainActor.run {
    let fixture = Fixture()
    fixture.children[fixture.root] = [fixture.close, fixture.sheet]
    let surface = fixture.surface()
    let dialog = surface.subscribe()
    let shown = fetch(dialog.menus![0], surface: surface, version: dialog.version, now: 1).items![0]
    precondition(press(shown, surface: surface, version: dialog.version, token: 3, allowed: false)?.pressed == false)
    precondition(press(shown, surface: surface, version: dialog.version, token: 3) == nil)

    // The stale Save row must not retarget a sibling's same-named dialog, even if listed as a child.
    fixture.children[fixture.root] = [fixture.close, fixture.otherSheet]
    precondition(press(shown, surface: surface, version: dialog.version, token: 4)?.pressed == false)
    precondition(surface.refresh()?.menus?.map(\.title) == ["File"])

    // An unresolved helper under the approved root never has its contents read or sent.
    fixture.children[fixture.root] = [fixture.close, fixture.foreign]
    precondition(press(shown, surface: surface, version: dialog.version, token: 5)?.pressed == false)
    precondition(!fixture.reads.contains(fixture.foreign))
    precondition(fixture.pressed.isEmpty)
    print("scoped-task-ui: revoked, replayed, unrelated and foreign controls refused")
}


await MainActor.run {
    let fixture = Fixture()
    let surface = fixture.surface()
    fixture.children[fixture.root] = [fixture.sheet] + Array(repeating: fixture.close, count: 31)
    precondition(ScopedTaskSurface<Int>.hasAttachedDialog(in: surface, matchingWindow: { nil }))
    precondition(ScopedTaskSurface<Int>.hasAttachedDialog(in: nil, matchingWindow: { fixture.surface() }))
    fixture.children[fixture.root] = nil
    fixture.attributes[fixture.root]?[ScopedTaskSurface<Int>.sheetsAttribute] = [fixture.sheet]
    precondition(surface.hasAttachedDialog)
    precondition(!ScopedTaskSurface<Int>.hasAttachedDialog(in: nil, matchingWindow: { nil }))
    print("scoped-task-ui: sheet detection passed with capped children and without a task surface")
}
