"""Each mutant changes one behavior in its own copy of the check's sources (one folder per mutant
under .build/checks/scoped-field/mutants/, never the file itself); the scoped-field check must
fail on every one. Compiled mutants run against the repository's coordinator, and mutants of the
coordinator text are read by the unmutated check from a copy in their own folder.
usage: mutants.py ROOT"""
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import module

CHECK = "scoped-field"
ROOT = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "..", "..", ".."))
OUT = os.path.join(ROOT, ".build", "checks", CHECK, "mutants")

PATH = "Sources/SillHost/ScopedAXPath.swift"
EDITOR = "Sources/SillHost/ScopedFieldEditor.swift"
EDIT = "Sources/StreamProtocol/ScopedFieldEdit.swift"
TAP = "Sources/StreamProtocol/ScopedFieldTap.swift"
COORDINATOR = "Sources/SillHost/StreamCoordinator.swift"

MUTANTS = [
    # The bounded ancestry walk.
    ("a repeated node is accepted instead of rejecting a cycle", PATH,
     "            guard withinBudget(), !path.contains(node), allowed(node) else { return nil }",
     "            guard withinBudget(), allowed(node) else { return nil }"),
    ("an expired budget is checked only at the root", PATH,
     "            guard withinBudget(), !path.contains(node), allowed(node) else { return nil }",
     "            guard !path.contains(node), allowed(node) else { return nil }"),
    ("the final budget check at the root is skipped", PATH,
     "            if node == root { return withinBudget() ? path : nil }",
     "            if node == root { return path }"),
    ("a disallowed ancestor on the path is accepted", PATH,
     "            guard withinBudget(), !path.contains(node), allowed(node) else { return nil }",
     "            guard withinBudget(), !path.contains(node) else { return nil }"),

    # The editor target walk and binding.
    ("a node owned by another process is accepted", EDITOR,
     "                                              allowed: { ax.owner($0) == pid && ax.isUnprotected($0) },",
     "                                              allowed: { ax.isUnprotected($0) },"),
    ("a protected ancestor on the path is accepted", EDITOR,
     "                                              allowed: { ax.owner($0) == pid && ax.isUnprotected($0) },",
     "                                              allowed: { ax.owner($0) == pid },"),
    ("an unavailable hit role is treated as an ordinary child", EDITOR,
     "            guard withinBudget(), let isEditor = ax.isEditor(candidate), withinBudget() else { return .blocked }",
     "            guard withinBudget(), let isEditor = ax.isEditor(candidate), withinBudget() else { return .ordinary }"),
    ("selecting a field does not clear the old binding", EDITOR,
     "    func select(_ field: Element, fieldTap: String? = nil, allowsAction: @escaping () -> Bool) {\n"
     "        clear()\n"
     "        guard allowsAction(), isEditor(field) else { return }",
     "    func select(_ field: Element, fieldTap: String? = nil, allowsAction: @escaping () -> Bool) {\n"
     "        guard allowsAction(), isEditor(field) else { return }"),
    ("selecting a nested non-editor leaf is accepted", EDITOR,
     "        guard allowsAction(), isEditor(field) else { return }",
     "        guard allowsAction() else { return }"),
    ("a failed focus leaves the click pending", EDITOR,
     "            guard allowsAction(), ax.focus(field) else { clear(); return }",
     "            guard allowsAction(), ax.focus(field) else { return }"),
    ("refresh ignores its action gate", EDITOR,
     "        if !allowsAction() || binding.epoch != ax.focusEpoch() || !currentFocus(in: binding.field)",
     "        if binding.epoch != ax.focusEpoch() || !currentFocus(in: binding.field)"),
    ("refresh ignores focus lost under the same epoch", EDITOR,
     "        if !allowsAction() || binding.epoch != ax.focusEpoch() || !currentFocus(in: binding.field)",
     "        if !allowsAction() || binding.epoch != ax.focusEpoch()"),
    ("a token outlives its focus epoch", EDITOR,
     "        guard let binding, binding.epoch == ax.focusEpoch() else { return nil }",
     "        guard let binding else { return nil }"),

    # The kind 201 receipt.
    ("a matched message is not consumed before the write", EDITOR,
     "        self.binding = nil\n"
     "        pending = edit.token",
     "        pending = edit.token"),
    ("receive ignores the action gate", EDITOR,
     "        guard ScopedFieldEdit.isValidText(edit.text), allowsAction(),\n"
     "              binding.epoch == ax.focusEpoch(), currentFocus(in: binding.field),\n"
     "              let mode = ax.writeMode(binding.field),\n"
     "              binding.epoch == ax.focusEpoch(), allowsAction() else {",
     "        guard ScopedFieldEdit.isValidText(edit.text),\n"
     "              binding.epoch == ax.focusEpoch(), currentFocus(in: binding.field),\n"
     "              let mode = ax.writeMode(binding.field),\n"
     "              binding.epoch == ax.focusEpoch() else {"),
    ("receive ignores focus lost under the same epoch", EDITOR,
     "        guard ScopedFieldEdit.isValidText(edit.text), allowsAction(),\n"
     "              binding.epoch == ax.focusEpoch(), currentFocus(in: binding.field),",
     "        guard ScopedFieldEdit.isValidText(edit.text), allowsAction(),\n"
     "              binding.epoch == ax.focusEpoch(),"),
    ("receive ignores a changed focus epoch", EDITOR,
     "        guard ScopedFieldEdit.isValidText(edit.text), allowsAction(),\n"
     "              binding.epoch == ax.focusEpoch(), currentFocus(in: binding.field),\n"
     "              let mode = ax.writeMode(binding.field),\n"
     "              binding.epoch == ax.focusEpoch(), allowsAction() else {",
     "        guard ScopedFieldEdit.isValidText(edit.text), allowsAction(),\n"
     "              currentFocus(in: binding.field),\n"
     "              let mode = ax.writeMode(binding.field),\n"
     "              allowsAction() else {"),
    ("receive ignores the text control rules", EDITOR,
     "        guard ScopedFieldEdit.isValidText(edit.text), allowsAction(),\n"
     "              binding.epoch == ax.focusEpoch(), currentFocus(in: binding.field),",
     "        guard allowsAction(),\n"
     "              binding.epoch == ax.focusEpoch(), currentFocus(in: binding.field),"),
    ("a successful write does not require verification", EDITOR,
     "            guard ax.verified(binding.field, mode, edit.text) else { continue }",
     "            guard true else { continue }"),
    ("a verification miss stops trying", EDITOR,
     "            guard ax.verified(binding.field, mode, edit.text) else { continue }",
     "            guard ax.verified(binding.field, mode, edit.text) else { break }"),
    ("a failed write is reported as refused", EDITOR,
     "        guard ax.write(binding.field, mode, edit.text) else {\n"
     "            return .init(token: edit.token, outcome: .unknown)\n"
     "        }",
     "        guard ax.write(binding.field, mode, edit.text) else {\n"
     "            return .init(token: edit.token, outcome: .refused)\n"
     "        }"),
    ("a continuation token is handed back when none was offered", EDITOR,
     "                return .init(token: edit.token, outcome: .inserted, nextToken: offersContinuation ? nextToken : nil)",
     "                return .init(token: edit.token, outcome: .inserted, nextToken: nextToken)"),
    ("a continuation keeps the old tap tag", EDITOR,
     "                self.binding = Binding(token: nextToken, field: binding.field, epoch: binding.epoch, fieldTap: nil)",
     "                self.binding = Binding(token: nextToken, field: binding.field, epoch: binding.epoch, fieldTap: binding.fieldTap)"),
    ("an inline binding mints a token without a write mode", EDITOR,
     "        let token = ax.writeMode(field).map { _ in UUID().uuidString.lowercased() }",
     "        let token: String? = UUID().uuidString.lowercased()"),
    ("window adoption ignores its action gate", EDITOR,
     "    func adoptFocusedAfterPress(previous: Element?, fieldTap: String? = nil, allowsAction: @escaping () -> Bool) {\n"
     "        guard allowsAction() else { return }",
     "    func adoptFocusedAfterPress(previous: Element?, fieldTap: String? = nil, allowsAction: @escaping () -> Bool) {"),
    ("the already resolved editor is adopted again", EDITOR,
     "                if let previous, case .editor(let prevField) = self.editor(at: previous), prevField == field {\n"
     "                    continue\n"
     "                }\n",
     ""),

    # The wire request and text rules.
    ("a token in any case is valid", EDIT,
     "        return uuid.uuidString.lowercased() == token",
     "        return uuid.uuidString.lowercased() == token.lowercased()"),
    ("empty text is valid", EDIT,
     "        guard !text.isEmpty, text.utf8.count <= maxTextBytes else { return false }",
     "        guard text.utf8.count <= maxTextBytes else { return false }"),
    ("text over 8 KiB is valid", EDIT,
     "    public static let maxTextBytes = 8 * 1024",
     "    public static let maxTextBytes = 16 * 1024"),
    ("a C1 control is valid text", EDIT,
     "            return code >= 0x20 && !(0x7f...0x9f).contains(code) && !(0x2028...0x202e).contains(code)",
     "            return code >= 0x20 && !(0x2028...0x202e).contains(code)"),
    ("a line separator is valid text", EDIT,
     "            return code >= 0x20 && !(0x7f...0x9f).contains(code) && !(0x2028...0x202e).contains(code)",
     "            return code >= 0x20 && !(0x7f...0x9f).contains(code)"),
    ("the payload limit is 16 KiB", EDIT,
     "    public static let maxPayloadBytes = 18 * 1024",
     "    public static let maxPayloadBytes = 16 * 1024"),
    ("the payload limit is 20 KiB", EDIT,
     "    public static let maxPayloadBytes = 18 * 1024",
     "    public static let maxPayloadBytes = 20 * 1024"),

    # The tagged tap decision and release encoder.
    ("a scope without a tap is treated as untagged", TAP,
     "                tagged = fields.contains(.fieldTap) || fields.contains(.fieldTapScope)",
     "                tagged = fields.contains(.fieldTap)"),
    ("an invalid tap identifier is accepted", TAP,
     "        guard pointer.action == .leftUp, let identifier = pointer.fieldTap,\n"
     "              ScopedFieldEdit.isValidToken(identifier), let scope = pointer.fieldTapScope,",
     "        guard pointer.action == .leftUp, let identifier = pointer.fieldTap,\n"
     "              let scope = pointer.fieldTapScope,"),
    ("an invalid scope token is accepted", TAP,
     "              ScopedFieldEdit.isValidToken(scope), scope == expectedScope() else { return .reject }",
     "              scope == expectedScope() else { return .reject }"),
    ("a tap for another scope is accepted", TAP,
     "              ScopedFieldEdit.isValidToken(scope), scope == expectedScope() else { return .reject }",
     "              ScopedFieldEdit.isValidToken(scope) else { return .reject }"),
    ("a non-release pointer is rejected as untagged", TAP,
     "        guard pointer.action == .leftUp, let identifier = pointer.fieldTap,",
     "        guard let identifier = pointer.fieldTap,"),
    ("a tagged release forgets its scope", TAP,
     "        pointer[\"fieldTap\"] = fieldTap\n"
     "        pointer[\"fieldTapScope\"] = scope",
     "        pointer[\"fieldTap\"] = fieldTap"),
    ("a tagged release is encoded for any pointer action", TAP,
     "        guard case .pointer(.leftUp, _, _, _) = event, ScopedFieldEdit.isValidToken(fieldTap),",
     "        guard case .pointer = event, ScopedFieldEdit.isValidToken(fieldTap),"),

    # The coordinator's advertised scope and Home Mirror tap path, read as text.
    ("the host advertises tagged taps without the button hello", COORDINATOR,
     "            if authorizedRecipient, fieldTap, share.actions != nil || share.usesPanelPointer {",
     "            if authorizedRecipient, share.actions != nil || share.usesPanelPointer {"),
    ("the host advertises a mixed-case tap scope", COORDINATOR,
     "                list.fieldTapScope = share.publication.generation.uuidString.lowercased()",
     "                list.fieldTapScope = share.publication.generation.uuidString"),
    ("the Home Mirror press is balanced after the tap decision", COORDINATOR,
     "            injector.apply(event, in: .null, from: id)\n"
     "            if case .pointer(.leftUp, _, _, _) = event { sessionLog.debug(\"Mirror focus release\") }\n"
     "            guard case .pointer(.leftUp, let x, let y, _) = event, mirrorFieldTaps(id, connection),\n"
     "                  case .accepted(let token) = ScopedFieldTap.decision(in: message.payload, expectedScope: scope),\n"
     "                  let point = VirtualDesktopMode.globalTarget(x: x, y: y, window: mirror.bounds),\n"
     "                  mirror.bounds.contains(point) else { return }\n"
     "            sessionLog.debug(\"Mirror focus tagged\")\n"
     "            refreshMirrorFieldFocus(at: point, capture: mirror, connection: connection, scope: scope,\n"
     "                                    fieldTap: token, authorized: authorized)",
     "            if case .pointer(.leftUp, _, _, _) = event { sessionLog.debug(\"Mirror focus release\") }\n"
     "            guard case .pointer(.leftUp, let x, let y, _) = event, mirrorFieldTaps(id, connection),\n"
     "                  case .accepted(let token) = ScopedFieldTap.decision(in: message.payload, expectedScope: scope),\n"
     "                  let point = VirtualDesktopMode.globalTarget(x: x, y: y, window: mirror.bounds),\n"
     "                  mirror.bounds.contains(point) else { return }\n"
     "            sessionLog.debug(\"Mirror focus tagged\")\n"
     "            refreshMirrorFieldFocus(at: point, capture: mirror, connection: connection, scope: scope,\n"
     "                                    fieldTap: token, authorized: authorized)\n"
     "            injector.apply(event, in: .null, from: id)"),
    ("mirror field taps require no live consent", COORDINATOR,
     "        if connections[id] === connection, viewerModes[id]?.mirrorControlConsent == true { return true }",
     "        if connections[id] === connection { return true }"),
]


def run_in(exe, cwd):
    """Runs `exe` with `cwd`; returns (status, output)."""
    ran = subprocess.run([exe], cwd=cwd, capture_output=True, text=True, timeout=300)
    return ran.returncode, ran.stdout + ran.stderr


caught = 0
base = None
for index, (name, rel, old, new) in enumerate(MUTANTS, 1):
    label = f"m{index:02d} {name}"
    source = open(os.path.join(ROOT, rel)).read()
    if source.count(old) != 1:
        print(f"NOT APPLIED {label}: the text to change occurs {source.count(old)} times", flush=True)
        continue
    folder = os.path.join(OUT, f"m{index:02d}")
    shutil.rmtree(folder, ignore_errors=True)
    os.makedirs(folder, exist_ok=True)
    mutated = source.replace(old, new)
    if rel == COORDINATOR:
        # The coordinator is read as source text by the check, not compiled into it: run the
        # same check in a folder holding the one changed copy.
        if base is None:
            base = os.path.join(OUT, "base", "check")
            os.makedirs(os.path.dirname(base), exist_ok=True)
            ok, log = module.build(CHECK, ROOT, base)
            if not ok:
                raise SystemExit(f"the unmutated check does not compile: {log[:400]}")
        target = os.path.join(folder, rel)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        open(target, "w").write(mutated)
        status, output = run_in(base, folder)
    else:
        exe = os.path.join(folder, "check")
        ok, log = module.build(CHECK, ROOT, exe, {rel: mutated})
        if not ok:
            print(f"DOES NOT COMPILE {label}: {log[:400]}", flush=True)
            continue
        status, output = run_in(exe, ROOT)
    failed = [line[5:] for line in output.splitlines() if line.startswith("FAIL")]
    hit = status != 0
    caught += hit
    crash = f" (crashed: exit {status})" if status < 0 else ""
    print(f"{'caught' if hit else 'MISSED'} {label}: {len(failed)} failing{crash}"
          f"{', e.g. ' + failed[0][:110] if failed else ''}", flush=True)
print(f"{caught} of {len(MUTANTS)} mutants caught")
sys.exit(0 if caught == len(MUTANTS) else 1)
