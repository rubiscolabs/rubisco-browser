// The app's side of LadybirdIOS.h: the engine asks for a helper, and the Swift
// that runs the extensions provides it.

#include "../Classes/LadybirdIOS.h"

#include <AK/ByteString.h>
#include <AK/Vector.h>
#include <LibCore/MachPort.h>
#include <LibWebView/Process.h>

#include <mach/mach.h>

static LadybirdStartHelper s_start_helper = nullptr;

void ladybird_ios_set_helper_starter(LadybirdStartHelper start_helper)
{
    s_start_helper = start_helper;

    WebView::set_extension_helper_launcher(
        [](StringView name, ReadonlySpan<ByteString> arguments, Core::MachPort browser_send_right) -> ErrorOr<WebView::ExtensionHelper> {
            if (!s_start_helper)
                return Error::from_string_literal("The app has no way to start helper extensions");

            Vector<char const*> argument_pointers;
            for (auto const& argument : arguments)
                argument_pointers.append(argument.characters());

            ByteString helper_name { name };
            int32_t pid = -1;
            uint32_t helper_send_right = MACH_PORT_NULL;
            auto started = s_start_helper(helper_name.characters(), argument_pointers.data(), static_cast<int>(argument_pointers.size()),
                browser_send_right.port(), &pid, &helper_send_right);

            // NB: The message to the helper took a reference of its own to this right, which browser_send_right gives
            //     up as it goes out of scope.
            if (!started || helper_send_right == MACH_PORT_NULL)
                return Error::from_string_literal("The helper extension could not be started");

            return WebView::ExtensionHelper {
                .pid = pid,
                .send_right = Core::MachPort::adopt_right(helper_send_right, Core::MachPort::PortRight::Send),
            };
        });
}
