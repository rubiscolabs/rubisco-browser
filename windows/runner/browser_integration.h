#ifndef RUNNER_BROWSER_INTEGRATION_H_
#define RUNNER_BROWSER_INTEGRATION_H_

#include <windows.h>

#include <string>
#include <vector>

// What makes the app a browser to Windows: the links other programs open with
// it, and being among the programs that can be the default browser.

// The arguments of the command line that are something to open: a web address,
// or a file that is there, which is then given as the address of the file (UTF-8).
std::vector<std::string> LinksFromArguments(
    const std::vector<std::string>& arguments);

// The window of another instance of the app that is running, or null.
HWND FindRunningWindow();
// Marks a window as the one that links are sent to.
void MarkAsMainWindow(HWND window);

// Sends links to the window of a running instance, and brings it forward.
bool SendLinksToWindow(HWND window, const std::vector<std::string>& links);
// Whether a WM_COPYDATA is what SendLinksToWindow sent, and the links in it.
bool IsLinksMessage(LPARAM lparam);
std::vector<std::string> LinksFromCopyData(LPARAM lparam);
// Whether a started instance should hand its links to the running one. Not
// where RUBISCO_NEW_INSTANCE is set, as while developing.
bool WantsSingleInstance();

// Whether Windows opens web addresses with this app.
bool IsDefaultBrowser();
// Lists the app among the programs that can be the default browser, in the
// registry of the user, and opens the settings for the user to choose it, as
// Windows allows nothing else. The user's choice is seen by IsDefaultBrowser().
void RequestDefaultBrowser();

#endif  // RUNNER_BROWSER_INTEGRATION_H_
