// The extension's side of LadybirdIOS.h. Every helper's main() is linked into
// LadybirdKit under a name of its own (see ../CMakeLists.txt), and an extension
// runs the one it is for.

#include "../Classes/LadybirdIOS.h"
#include "resource_root.h"

#include <AK/ByteString.h>
#include <AK/Format.h>
#include <AK/NeverDestroyed.h>
#include <AK/Vector.h>
#include <LibCore/MachPort.h>
#include <LibCore/System.h>
#include <LibIPC/StartupTransport.h>
#include <LibIPC/Transport.h>
#include <LibMain/Main.h>

#include <atomic>
#include <fcntl.h>
#include <mach/mach.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

ErrorOr<int> ladybird_main_render(Main::Arguments);
ErrorOr<int> ladybird_main_gpu(Main::Arguments);
ErrorOr<int> ladybird_main_net(Main::Arguments);
ErrorOr<int> ladybird_main_image(Main::Arguments);

namespace {

using HelperMain = ErrorOr<int> (*)(Main::Arguments);

HelperMain main_of_helper(StringView name)
{
    if (name == "ladybird-render"sv)
        return ladybird_main_render;
    if (name == "ladybird-gpu"sv)
        return ladybird_main_gpu;
    if (name == "ladybird-net"sv)
        return ladybird_main_net;
    if (name == "ladybird-image"sv)
        return ladybird_main_image;
    return nullptr;
}

struct HelperInvocation {
    HelperMain main { nullptr };
    Vector<ByteString> arguments;
};

// Nothing shows what an extension writes, so keep its output in its
// temporary directory, where a development build's can be copied off the device:
//   xcrun devicectl device copy from --device <id> --domain-type appDataContainer \
//     --domain-identifier <extension's bundle id> --source tmp/ladybird-helper.log --destination .
void keep_output(char const* name)
{
    auto const* temporary_directory = getenv("TMPDIR");
    if (!temporary_directory)
        return;
    auto path = ByteString::formatted("{}/ladybird-helper.log", temporary_directory);
    // Runs are kept one after another, until there is too much to be worth it.
    struct stat existing {};
    auto start_over = stat(path.characters(), &existing) == 0 && existing.st_size > 64 * 1024;
    auto fd = open(path.characters(), O_WRONLY | O_CREAT | O_APPEND | (start_over ? O_TRUNC : 0), 0600);
    if (fd < 0)
        return;
    dup2(fd, STDOUT_FILENO);
    dup2(fd, STDERR_FILENO);
    close(fd);
    setvbuf(stdout, nullptr, _IOLBF, 0);
    warnln("Starting {} as process {}", name, getpid());
    atexit([] { warnln("The helper exited"); });
}

// A renderer recurses far deeper than a secondary thread's usual stack allows.
constexpr size_t helper_stack_size = 16 * 1024 * 1024;

// What LibMain's main() does around ladybird_main().
void* run_helper(void* context)
{
    auto& invocation = *static_cast<HelperInvocation*>(context);
    pthread_setname_np("Ladybird helper");
    tzset();

    if (auto result = Core::System::set_resource_limits(RLIMIT_NOFILE, 65536); result.is_error())
        warnln("Unable to increase open file limit: {}", result.error());

    Vector<char*> argv;
    Vector<StringView> strings;
    for (auto const& argument : invocation.arguments) {
        argv.append(const_cast<char*>(argument.characters()));
        strings.append(argument.view());
    }
    argv.append(nullptr);

    auto result = invocation.main({
        .argc = static_cast<int>(invocation.arguments.size()),
        .argv = argv.data(),
        .strings = strings.span(),
    });

    if (result.is_error())
        warnln("Runtime error: {}", result.release_error());

    // The helper is done when the engine has let go of it, and its extension with it.
    exit(result.is_error() ? 1 : result.value());
}

}

bool ladybird_ios_run_helper(char const* name, char const* const* arguments, int argument_count,
    uint32_t engine_send_right, uint32_t* helper_send_right)
{
    static std::atomic_flag s_started = ATOMIC_FLAG_INIT;
    auto helper_main = main_of_helper({ name, strlen(name) });
    if (!helper_main || engine_send_right == MACH_PORT_NULL || s_started.test_and_set())
        return false;

    keep_output(name);

    auto receive_right = Core::MachPort::create_with_right(Core::MachPort::PortRight::Receive);
    if (receive_right.is_error())
        return false;
    auto send_right = receive_right.value().insert_right(Core::MachPort::MessageRight::MakeSend);
    if (send_right.is_error())
        return false;

    // The engine may send before the transport here is constructed.
    IPC::Transport::raise_receive_queue_limit(receive_right.value());
    IPC::set_startup_transport_ports(receive_right.release_value(),
        Core::MachPort::adopt_right(engine_send_right, Core::MachPort::PortRight::Send));

    ladybird_ios_use_bundled_resources();

    // Lives as long as the process does.
    auto* invocation = new HelperInvocation { .main = helper_main, .arguments = {} };
    invocation->arguments.append(ByteString { name });
    for (int i = 0; i < argument_count; ++i)
        invocation->arguments.append(ByteString { arguments[i] });

    pthread_attr_t attributes;
    pthread_attr_init(&attributes);
    pthread_attr_setstacksize(&attributes, helper_stack_size);
    pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
    pthread_attr_set_qos_class_np(&attributes, QOS_CLASS_USER_INITIATED, 0);
    pthread_t thread;
    auto created = pthread_create(&thread, &attributes, run_helper, invocation) == 0;
    pthread_attr_destroy(&attributes);
    if (!created)
        return false;

    *helper_send_right = send_right.value().release();
    return true;
}
