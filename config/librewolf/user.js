// Enable custom userChrome.css and userContent.css support
user_pref("toolkit.legacyUserProfileCustomizations.stylesheets", true);

// Warn on closing browser with multiple tabs
user_pref("browser.tabs.warnOnClose", true);

// Always hide the bookmarks toolbar
user_pref("browser.toolbars.bookmarks.visibility", "never");

// Set Firefox Dark Theme

// Seting dark mode automatically (not as good as doing it manually)
user_pref("ui.systemUsesDarkTheme", 1);
user_pref("browser.in-content.dark-mode", true);
user_pref("widget.disable-dark-scrollbar", false);
user_pref("devtools.theme", "dark");
user_pref("browser.theme.content-theme", 0);
user_pref("browser.theme.toolbar-theme", 0);

// Vertical Tabs & Sidebar
user_pref("sidebar.revamp", true);
user_pref("sidebar.verticalTabs", true);
user_pref("sidebar.visibility", "expand-on-hover");

// Show the Compact Mode option in Firefox customization settings
user_pref("browser.compactmode.show", true);

// Set browser interface density
// 0 = Normal, 1 = Compact, 2 = Touch
user_pref("browser.uidensity", 1);

// Address Bar & Search Suggestions
user_pref("browser.search.suggest.enabled", true);
user_pref("browser.urlbar.suggest.history", true);
user_pref("browser.urlbar.suggest.bookmark", true);

// Enable auto scroll
user_pref("general.autoScroll", true);
