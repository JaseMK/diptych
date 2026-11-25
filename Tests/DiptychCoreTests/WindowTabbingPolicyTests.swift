import Testing
@testable import DiptychCore

@Suite struct WindowTabbingPolicyTests {
    @Test func modeFollowsSetting() {
        #expect(TabbingPolicy.mode(openInTabs: true) == .preferred)
        #expect(TabbingPolicy.mode(openInTabs: false) == .automatic)
    }

    @Test func openInTabsAlwaysJoins() {
        for pref in [TabbingPolicy.SystemPreference.always, .inFullScreen, .manual] {
            #expect(TabbingPolicy.shouldJoinAsTab(mode: .preferred, systemPreference: pref, hostIsFullScreen: false))
        }
    }

    @Test func automaticFollowsSystemSettings() {
        #expect(TabbingPolicy.shouldJoinAsTab(mode: .automatic, systemPreference: .always, hostIsFullScreen: false))
        #expect(!TabbingPolicy.shouldJoinAsTab(mode: .automatic, systemPreference: .inFullScreen, hostIsFullScreen: false))
        #expect(TabbingPolicy.shouldJoinAsTab(mode: .automatic, systemPreference: .inFullScreen, hostIsFullScreen: true))
        #expect(!TabbingPolicy.shouldJoinAsTab(mode: .automatic, systemPreference: .manual, hostIsFullScreen: true))
    }

    @Test func tabBarWantedOnlyWithTabsOn() {
        #expect(TabbingPolicy.wantsTabBar(openInTabs: true, showTabBar: true))
        #expect(!TabbingPolicy.wantsTabBar(openInTabs: true, showTabBar: false))
        #expect(!TabbingPolicy.wantsTabBar(openInTabs: false, showTabBar: true))
        #expect(!TabbingPolicy.wantsTabBar(openInTabs: false, showTabBar: false))
    }

    @Test func loneWindowMatchesWhatIsWanted() {
        #expect(TabbingPolicy.shouldToggleTabBar(wanted: true, tabCount: 1, isTabBarVisible: false))
        #expect(!TabbingPolicy.shouldToggleTabBar(wanted: true, tabCount: 1, isTabBarVisible: true))
        #expect(TabbingPolicy.shouldToggleTabBar(wanted: false, tabCount: 1, isTabBarVisible: true))
        #expect(!TabbingPolicy.shouldToggleTabBar(wanted: false, tabCount: 1, isTabBarVisible: false))
        // A window not yet in a tab group reports no tabs.
        #expect(TabbingPolicy.shouldToggleTabBar(wanted: true, tabCount: 0, isTabBarVisible: false))
    }

    @Test func severalTabsAreLeftToAppKit() {
        #expect(!TabbingPolicy.shouldToggleTabBar(wanted: false, tabCount: 2, isTabBarVisible: true))
        #expect(!TabbingPolicy.shouldToggleTabBar(wanted: true, tabCount: 3, isTabBarVisible: false))
    }

    @Test func remembersOnlyALoneWindowsChoiceWithTabsOn() {
        #expect(TabbingPolicy.rememberedTabBarChoice(openInTabs: true, tabCount: 1, isTabBarVisible: false) == false)
        #expect(TabbingPolicy.rememberedTabBarChoice(openInTabs: true, tabCount: 1, isTabBarVisible: true) == true)
        #expect(TabbingPolicy.rememberedTabBarChoice(openInTabs: true, tabCount: 0, isTabBarVisible: true) == true)
        #expect(TabbingPolicy.rememberedTabBarChoice(openInTabs: true, tabCount: 2, isTabBarVisible: true) == nil)
        #expect(TabbingPolicy.rememberedTabBarChoice(openInTabs: false, tabCount: 1, isTabBarVisible: false) == nil)
    }

    @Test func identifierIsStable() {
        #expect(TabbingPolicy.tabbingIdentifier == "com.diptych.document")
    }
}
