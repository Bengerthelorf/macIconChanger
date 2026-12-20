//
//  ApplicationSettingsView.swift
//  IconChanger
//

import SwiftUI

struct ApplicationSettingsView: View {
    var body: some View {
        VSplitView {
            ApplicationAliasSettingsView()
                .frame(minHeight: 200, idealHeight: 360)
                .padding(.bottom, 8)

            ApplicationFolderSettingsView()
                .frame(minHeight: 110, idealHeight: 140)
                .padding(.top, 8)
        }
        .padding()
    }
}
