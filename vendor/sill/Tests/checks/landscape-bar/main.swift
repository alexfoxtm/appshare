// The landscape stream bar's VoiceOver region (issue #132). Reads StreamScreen.swift as source
// text: the region name comes from StreamScreen.Region, is applied once to the TopBar in
// StreamScreen.landscape, and leaves every button and the Menus button with its own label.
import Foundation

var fails = 0, passes = 0
func check(_ name: String, _ ok: Bool) {
    if ok { passes += 1; print("ok   \(name)") } else { fails += 1; print("FAIL \(name)") }
}

let sourcePath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "iOSClient/StreamScreen.swift"
let stream = try String(contentsOfFile: sourcePath, encoding: .utf8)

// MARK: - The region name (StreamScreen.Region)

let regionBlock: String
if let start = stream.range(of: "enum Region: CaseIterable {") {
    let rest = stream[start.upperBound...]
    regionBlock = String(rest.components(separatedBy: "\n    }").first ?? String(rest))
} else {
    regionBlock = ""
}

func regionLabel(in block: String) -> String? {
    let needle = "case .bar: \""
    guard let range = block.range(of: needle) else { return nil }
    let rest = block[range.upperBound...]
    guard let end = rest.firstIndex(of: "\"") else { return nil }
    return String(rest[..<end])
}

let label = regionLabel(in: regionBlock)
check("the landscape bar has a region table", !regionBlock.isEmpty)
check("the region table names only the bar", regionBlock.contains("case bar")
      && regionBlock.components(separatedBy: "case .").count == 2)
check("the region name is not empty", !(label ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
check("the region name is Toolbar, matching issue 64", label == "Toolbar")

// MARK: - The bar applies that name once, to TopBar, before its transition

let landscape = stream.components(separatedBy: "private func landscape(").last?
    .components(separatedBy: "private func portrait(").first ?? ""
let barCall = landscape.components(separatedBy: "TopBar(client:").last?
    .components(separatedBy: "contentArea(").first ?? ""
check("landscape still draws TopBar", landscape.contains("TopBar(client:"))
check("the landscape bar applies the region name", barCall.contains(".regionLabel(StreamScreen.Region.bar.label)"))
if let labelRange = barCall.range(of: ".regionLabel(StreamScreen.Region.bar.label)"),
   let transitionRange = barCall.range(of: ".transition(chromeTransition)") {
    check("the region label is applied before the transition", labelRange.lowerBound < transitionRange.lowerBound)
} else {
    check("the region label is applied before the transition", false)
}

// MARK: - The helper is a VoiceOver container and keeps its children

let helper = stream.components(separatedBy: "func regionLabel(_ label: String) -> some View {").last?
    .components(separatedBy: "private struct TopBar: View {").first ?? ""
check("regionLabel uses accessibilityElement(children: .contain)",
      helper.contains("accessibilityElement(children: .contain)"))
check("regionLabel sets the name with accessibilityLabel", helper.contains("accessibilityLabel(label)"))
check("regionLabel handles only the region, not the buttons",
      !helper.contains("accessibilityLabel(\"") && !helper.contains("accessibilityHidden"))

// MARK: - Each button keeps its own label; the Menus button has no container label

let topBar = stream.components(separatedBy: "private struct TopBar: View {").last?
    .components(separatedBy: "// MARK: - Spotlight").first ?? ""
let menus = topBar.components(separatedBy: "if client.menus.hasMenus, menusFit {").last?
    .components(separatedBy: "TextScaleControl(").first ?? ""
check("the Menus button has no container label",
      !menus.contains("regionLabel") && !menus.contains("accessibilityElement") && !menus.contains(".accessibilityLabel"))
check("the bar's buttons keep their own labels",
      topBar.contains("BarButton(open: open") && topBar.contains("accessibilityLabel: accessibilityLabel"))

print("\(passes) passed, \(fails) failed")
if fails != 0 { exit(1) }
