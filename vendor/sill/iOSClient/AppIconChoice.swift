// Adapted from Saffsanity/sill's App Icon picker for AppShare.
// Licensed under Apache-2.0. See ../LICENSE and AppIcon-NOTICE.txt.

import Foundation

enum AppIconChoice: String, CaseIterable, Identifiable {
    case original
    case community
    case community2
    case windowsill
    case ipadDesktop
    case laptopFold
    case glassPhone
    case retroBlue
    case retroSunshine
    case houseplant
    case pointAndTouch

    var id: String { rawValue }

    static let standard = AppIconChoice.original

    enum Category: String, CaseIterable, Identifiable {
        case appShare
        case community
        case devices
        case retro
        case playful

        var id: String { rawValue }

        var title: String {
            switch self {
            case .appShare: return "AppShare"
            case .community: return "Community"
            case .devices: return "Devices"
            case .retro: return "Retro"
            case .playful: return "Playful"
            }
        }

        var choices: [AppIconChoice] { AppIconChoice.allCases.filter { $0.category == self } }
    }

    var category: Category {
        switch self {
        case .original: return .appShare
        case .community, .community2, .windowsill: return .community
        case .ipadDesktop, .laptopFold, .glassPhone: return .devices
        case .retroBlue, .retroSunshine: return .retro
        case .houseplant, .pointAndTouch: return .playful
        }
    }

    var iconName: String {
        switch self {
        case .original: return "AppIcon"
        case .community: return "AppIconCommunity"
        case .community2: return "AppIconCommunity2"
        case .windowsill: return "AppIconWindowsill"
        case .ipadDesktop: return "AppIconIPadDesktop"
        case .laptopFold: return "AppIconLaptopFold"
        case .glassPhone: return "AppIconGlassPhone"
        case .retroBlue: return "AppIconRetroBlue"
        case .retroSunshine: return "AppIconRetroSunshine"
        case .houseplant: return "AppIconHouseplant"
        case .pointAndTouch: return "AppIconPointAndTouch"
        }
    }

    var alternateIconName: String? { self == Self.standard ? nil : iconName }

    var previewImageName: String { iconName + "Preview" }

    var author: String? {
        switch self {
        case .community, .community2: return "grub-basket"
        case .windowsill: return "joannou"
        case .original, .ipadDesktop, .laptopFold, .glassPhone, .retroBlue, .retroSunshine, .houseplant,
             .pointAndTouch: return nil
        }
    }

    var title: String {
        switch self {
        case .original: return "Original"
        case .community: return "Lifted"
        case .community2: return "Mac in Hand"
        case .windowsill: return "Windowsill"
        case .ipadDesktop: return "iPad Desktop"
        case .laptopFold: return "Laptop Fold"
        case .glassPhone: return "Glass Phone"
        case .retroBlue: return "Sill Blue"
        case .retroSunshine: return "Sunshine"
        case .houseplant: return "Houseplant"
        case .pointAndTouch: return "Point and Touch"
        }
    }

    var credit: String? { author.map { "by \($0)" } }

    var spoken: String { "\(title) icon" + (credit.map { ", \($0)" } ?? "") }

    // MARK: Which icon shows, and what a tap asks of iOS

    // UIKit owns the saved name. An unknown name displays the primary icon.
    static func current(alternateIconName name: String?) -> AppIconChoice {
        guard let name else { return standard }
        return allCases.first { $0.alternateIconName == name } ?? standard
    }

    enum Request: Equatable {
        case none
        case set(String?)
    }

    // Compare the UIKit name so choosing Original also clears a stale alternate.
    static func request(_ choice: AppIconChoice, from name: String?) -> Request {
        choice.alternateIconName == name ? .none : .set(choice.alternateIconName)
    }

    static func offered(supportsAlternateIcons: Bool) -> Bool {
        supportsAlternateIcons && allCases.count > 1
    }

    static let failed = "AppShare couldn’t change the icon. Try again."
}
