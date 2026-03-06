//
//  AccessibilityWindow.swift
//  Rectangle
//
//  Created by Ryan Hanson on 6/13/19.
//  Copyright © 2019 Ryan Hanson. All rights reserved.
//

import Cocoa

class AccessibilityWindowController: NSWindowController {
    
    override func windowDidLoad() {
        super.windowDidLoad()
        let closeButton = self.window?.standardWindowButton(.closeButton)
        closeButton?.target = self
        closeButton?.action = #selector(quit)

        if let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String {
            window?.title = window?.title.replacingOccurrences(of: "Rectangle", with: appName) ?? "Authorize \(appName)"
        }
    }
    
    @objc func quit() {
        exit(1)
    }
    
}

class AccessibilityViewController: NSViewController {

    @IBOutlet weak var authorizeTitleField: NSTextField!
    @IBOutlet weak var permissionDescriptionField: NSTextField!
    @IBOutlet weak var enableAppField: NSTextField!
    @IBOutlet weak var sysPrefsPathField: NSTextField!
    @IBOutlet weak var openSysPrefsButton: NSButton!
    @IBOutlet weak var padlockField: NSTextField!

    override func viewDidLoad() {
        let appName = (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? "Rectangle"

        authorizeTitleField.stringValue = authorizeTitleField.stringValue.replacingOccurrences(of: "Rectangle", with: appName)
        permissionDescriptionField.stringValue = permissionDescriptionField.stringValue.replacingOccurrences(of: "Rectangle", with: appName)
        enableAppField.stringValue = enableAppField.stringValue.replacingOccurrences(of: "Rectangle.app", with: "\(appName).app")

        if #available(OSX 13, *) {
            sysPrefsPathField.stringValue =  NSLocalizedString(
                "Go to System Settings → Privacy & Security → Accessibility", tableName: "Main", value: "", comment: "")
            openSysPrefsButton.title = NSLocalizedString(
                "Open System Settings", tableName: "Main", value: "", comment: "")
            padlockField.isHidden = true
        }
    }
    
    @IBAction func openSystemPrefs(_ sender: Any) {
        NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}
