import ExpoModulesCore
import UIKit

/// A region root that stays a non-element. iOS speaks the label on entry when
/// the view is a landmark container, and the controls inside remain their own
/// accessibility elements.
final class T3AccessibilityRegionView: ExpoView {
  var regionLabel: String? {
    didSet { accessibilityLabel = regionLabel }
  }

  var containerType = "landmark" {
    didSet { applyContainerType() }
  }

  required init(appContext: AppContext? = nil) {
    super.init(appContext: appContext)
    isAccessibilityElement = false
    applyContainerType()
  }

  private func applyContainerType() {
    switch containerType {
    case "semanticGroup": accessibilityContainerType = .semanticGroup
    case "list": accessibilityContainerType = .list
    case "none": accessibilityContainerType = .none
    default: accessibilityContainerType = .landmark
    }
  }
}
