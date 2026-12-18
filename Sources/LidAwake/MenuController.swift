import AppKit
import LidAwakeCore

/// 菜单动作的携带者（NSMenuItem.representedObject 必须是对象）。
final class ActionBox: NSObject {
    let action: MenuAction
    init(action: MenuAction) {
        self.action = action
    }
}

/// 把 Core 的菜单模型渲染成 NSMenu。
final class MenuController {
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private weak var target: AnyObject?
    private let selector: Selector

    init(statusItem: NSStatusItem, target: AnyObject, selector: Selector) {
        self.statusItem = statusItem
        self.target = target
        self.selector = selector
        menu.autoenablesItems = false
        statusItem.menu = menu
    }

    func rebuild(_ items: [MenuItemModel]) {
        menu.removeAllItems()
        for model in items {
            add(model, to: menu)
        }
    }

    func updateIcon(keepingAwake: Bool, helperMissing: Bool, tooltip: String) {
        let symbol: String
        if helperMissing {
            symbol = "bolt.horizontal.circle"
        } else {
            symbol = keepingAwake ? "bolt.fill" : "bolt.slash"
        }
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
            button.image = image
            button.image?.isTemplate = true
            // 图标资源缺失时用文字兜底，避免出现"按钮在、却一片空白"。
            button.title = image == nil ? "\u{26A1}" : ""
            button.toolTip = tooltip
        }
    }

    /// 状态栏图标是否真的看得见（菜单栏被塞满时系统会把它整个藏起来）。
    var isIconVisible: Bool {
        guard statusItem.isVisible, let button = statusItem.button else { return false }
        if button.image == nil && button.title.isEmpty { return false }
        if let window = button.window, !window.isVisible { return false }
        return true
    }

    /// 恢复被系统藏起来或丢失图标的按钮（重复实例被再次打开时调用）。
    func restoreIcon(keepingAwake: Bool, helperMissing: Bool, tooltip: String) {
        if !isIconVisible {
            // 重新挂回状态栏，系统才会把它重新画出来。
            statusItem.isVisible = false
            statusItem.isVisible = true
        }
        updateIcon(keepingAwake: keepingAwake, helperMissing: helperMissing, tooltip: tooltip)
    }

    /// 弹出菜单：给用户一个可见的操作入口。
    func presentMenu() {
        statusItem.button?.performClick(nil)
    }

    /// 直接把菜单弹在鼠标位置：不依赖状态栏按钮能不能被点击，
    /// 也不依赖菜单栏还有没有空位（菜单栏被塞满时按钮可能被系统藏起来）。
    func popUpMenu() {
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private func add(_ model: MenuItemModel, to menu: NSMenu) {
        switch model.style {
        case .separator:
            menu.addItem(.separator())
        case .info:
            let item = NSMenuItem(title: model.title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        case .warning, .action, .check:
            var title = model.title
            if model.style == .check && model.isChecked {
                title = "✓ " + title
            }
            let item = NSMenuItem(title: title,
                                  action: model.action == nil ? nil : selector,
                                  keyEquivalent: "")
            item.target = target
            item.isEnabled = model.isEnabled
            if let action = model.action {
                item.representedObject = ActionBox(action: action)
            }
            if let children = model.children, !children.isEmpty {
                let submenu = NSMenu()
                submenu.autoenablesItems = false
                for child in children {
                    add(child, to: submenu)
                }
                item.submenu = submenu
            }
            menu.addItem(item)
        }
    }
}
