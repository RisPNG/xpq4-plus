#include <dcopclient.h>
#include <kipc.h>
#include <kuniqueapplication.h>
#include <qxembed.h>
#include <tqapplication.h>
#include <tqdesktopwidget.h>
#include <tdeapplication.h>
#include <tdecmdlineargs.h>
#include <tdeinstance.h>
#include <twin.h>
#include <twinmodule.h>
#include <tqcursor.h>
#include <tqprogressbar.h>
#include <tqscrollbar.h>
#include <tqsocketnotifier.h>
#include <tqtimer.h>

#include <X11/extensions/Xrandr.h>

#include <cerrno>
#include <charconv>
#include <cstdio>
#include <cstring>
#include <memory>
#include <string>
#include <string_view>
#include <unordered_map>
#include <unordered_set>
#include <vector>
#include <unistd.h>

class ControlInput : public TQSocketNotifier {
    TQ_OBJECT

public:
    ControlInput() : TQSocketNotifier(STDIN_FILENO, TQSocketNotifier::Read) {
        connect(this, TQ_SIGNAL(activated(int)), this, TQ_SLOT(read_updates()));
    }

signals:
    void received(const char *first, const char *last);

private slots:
    void read_updates() {
        char buffer[256];
        const ssize_t size = read(STDIN_FILENO, buffer, sizeof(buffer));
        if (size < 0 && errno == EINTR)
            return;
        if (size <= 0) {
            tqApp->exit(size < 0 ? 1 : 0);
            return;
        }

        updates.append(buffer, size);
        std::size_t start = 0;
        for (std::size_t newline = updates.find('\n'); newline != std::string::npos;
             newline = updates.find('\n', start)) {
            emit received(updates.data() + start, updates.data() + newline);
            start = newline + 1;
        }
        updates.erase(0, start);
    }

private:
    std::string updates;
};

class ProgressBar : public TQProgressBar {
    TQ_OBJECT

public:
    explicit ProgressBar(ControlInput &input) : TQProgressBar(100) {
        setPercentageVisible(false);
        setMinimumHeight(sizeHint().height());
        setProgress(0);
        connect(&input, TQ_SIGNAL(received(const char*, const char*)),
                this, TQ_SLOT(apply_update(const char*, const char*)));
    }

protected:
    void styleChange(TQStyle &old_style) override {
        TQProgressBar::styleChange(old_style);
        setMinimumHeight(sizeHint().height());
    }

    void fontChange(const TQFont &old_font) override {
        TQProgressBar::fontChange(old_font);
        setMinimumHeight(sizeHint().height());
    }

private slots:
    void apply_update(const char *first, const char *last) {
        int percentage = 0;
        const auto parsed = std::from_chars(first, last, percentage);
        if (parsed.ec == std::errc{} && parsed.ptr == last && percentage >= 0 && percentage <= 100)
            setProgress(percentage);
    }
};

class ScrollBar : public TQScrollBar {
    TQ_OBJECT

public:
    ScrollBar(ControlInput &input, TQt::Orientation orientation) : TQScrollBar(orientation, nullptr) {
        update_thickness();
        connect(&input, TQ_SIGNAL(received(const char*, const char*)),
                this, TQ_SLOT(apply_update(const char*, const char*)));
        connect(this, TQ_SIGNAL(valueChanged(int)), this, TQ_SLOT(report_value(int)));
    }

protected:
    void styleChange(TQStyle &old_style) override {
        TQScrollBar::styleChange(old_style);
        update_thickness();
    }

    void fontChange(const TQFont &old_font) override {
        TQScrollBar::fontChange(old_font);
        update_thickness();
    }

private slots:
    void apply_update(const char *first, const char *last) {
        struct {
            int lower;
            int upper;
            int step;
            int page;
            int value;
        } adjustment{};

        for (int *field : {&adjustment.lower, &adjustment.upper, &adjustment.step,
                          &adjustment.page, &adjustment.value}) {
            const auto parsed = std::from_chars(first, last, *field);
            if (parsed.ec != std::errc{})
                return;
            if (field == &adjustment.value) {
                if (parsed.ptr != last)
                    return;
            } else {
                if (parsed.ptr == last || *parsed.ptr != ' ')
                    return;
                first = parsed.ptr + 1;
            }
        }

        const bool range_changed = adjustment.lower != minValue() || adjustment.upper != maxValue();
        blockSignals(true);
        setRange(adjustment.lower, adjustment.upper);
        setSteps(adjustment.step, adjustment.page);
        setValue(adjustment.value);
        blockSignals(false);
        if (range_changed)
            update();
    }

    void report_value(int value) {
        std::printf("%d\n", value);
        std::fflush(stdout);
    }

private:
    void update_thickness() {
        if (orientation() == TQt::Vertical)
            setFixedWidth(sizeHint().width());
        else
            setFixedHeight(sizeHint().height());
    }
};

class MonitorDesktop : public KUniqueApplication {
    TQ_OBJECT

public:
    MonitorDesktop() : KUniqueApplication(false), windows(this) {
        connect(&windows, TQ_SIGNAL(windowRemoved(WId)), this, TQ_SLOT(forget(WId)));
        connect(&windows, TQ_SIGNAL(windowChanged(WId)), this, TQ_SLOT(update(WId)));
        connect(&settle, TQ_SIGNAL(timeout()), this, TQ_SLOT(check_pending()));
    }

    int newInstance() override {
        const auto areas = monitor_geometries();
        const auto cursor = TQCursor::pos();
        int target = -1;
        for (std::size_t index = 0; index < areas.size(); ++index) {
            if (areas[index].contains(cursor)) {
                target = static_cast<int>(index);
                break;
            }
        }
        if (target < 0) {
            quit_if_idle();
            return 0;
        }

        struct Window {
            WId id;
            WId parent;
            WId group;
            bool can_minimize;
        };
        std::vector<Window> managed;
        std::unordered_set<WId> restore;
        std::unordered_set<WId> hide;
        const int workspace = windows.currentDesktop();
        for (const auto id : windows.stackingOrder()) {
            const auto info = KWin::windowInfo(id, NET::WMWindowType | NET::WMDesktop | NET::WMGeometry |
                NET::WMKDEFrameStrut | NET::WMState | NET::XAWMState,
                NET::WM2AllowedActions | NET::WM2TransientFor | NET::WM2GroupLeader);
            if (!info.valid())
                continue;
            const auto type = info.windowType(static_cast<int>(NET::AllTypesMask));
            const bool app = type == NET::Normal || type == NET::Dialog || type == NET::Utility || type == NET::Unknown;
            const bool on_target = app && info.isOnDesktop(workspace) && monitor_for(info.frameGeometry(), areas) == target;
            managed.push_back({id, info.transientFor(), info.groupLeader(), info.actionSupported(NET::ActionMinimize)});
            if (on_target && minimized.count(id))
                restore.insert(id);
            if (on_target && !info.isMinimized() && info.mappingState() == NET::Visible)
                hide.insert(id);
        }

        const bool restoring = !restore.empty();
        auto &candidates = restoring ? restore : hide;
        // TWin changes a window's transients with it. Leave parents in place when a transient must stay as it is.
        const auto root = tqt_xrootwin();
        bool changed;
        do {
            changed = false;
            for (const auto &window : managed) {
                if (!window.parent || candidates.count(window.id))
                    continue;
                if (window.parent != root) {
                    changed |= candidates.erase(window.parent) != 0;
                } else if (window.group) {
                    for (const auto &member : managed) {
                        if (window.group == member.group)
                            changed |= candidates.erase(member.id) != 0;
                    }
                }
            }
        } while (changed);
        for (const auto &window : managed) {
            if (!candidates.count(window.id))
                continue;
            if (restoring) {
                KWin::deIconifyWindow(window.id, false);
                minimized.erase(window.id);
            } else {
                minimized.emplace(window.id, false);
                if (window.can_minimize)
                    KWin::iconifyWindow(window.id, false);
            }
        }
        if (!restoring && !candidates.empty())
            settle.start(500, true);
        flushX();
        quit_if_idle();
        return 0;
    }

private slots:
    void forget(WId id) {
        minimized.erase(id);
        quit_if_idle();
    }

    void update(WId id) {
        const auto tracked = minimized.find(id);
        if (tracked == minimized.end())
            return;
        const auto info = KWin::windowInfo(id, NET::WMState | NET::XAWMState);
        if (info.valid() && info.isMinimized())
            tracked->second = true;
        else if (tracked->second || !info.valid())
            forget(id);
    }

    void check_pending() {
        for (auto tracked = minimized.begin(); tracked != minimized.end();) {
            if (tracked->second || KWin::windowInfo(tracked->first, NET::WMState | NET::XAWMState).isMinimized()) {
                tracked->second = true;
                ++tracked;
            } else {
                tracked = minimized.erase(tracked);
            }
        }
        quit_if_idle();
    }

private:
    std::vector<TQRect> monitor_geometries() const {
        std::vector<TQRect> areas;
        Display *connection = tqt_xdisplay();
        int major = 0, minor = 0;
        if (XRRQueryVersion(connection, &major, &minor) && (major > 1 || (major == 1 && minor >= 5))) {
            int count = 0;
            XRRMonitorInfo *monitors = XRRGetMonitors(connection, tqt_xrootwin(), True, &count);
            for (int index = 0; index < count; ++index) {
                const auto &monitor = monitors[index];
                areas.emplace_back(monitor.x, monitor.y, monitor.width, monitor.height);
            }
            if (monitors)
                XRRFreeMonitors(monitors);
        }
        if (areas.empty()) {
            for (int index = 0; index < desktop()->numScreens(); ++index)
                areas.push_back(desktop()->screenGeometry(index));
        }
        return areas;
    }

    static int monitor_for(const TQRect &frame, const std::vector<TQRect> &areas) {
        int monitor = -1;
        long largest = 0;
        for (std::size_t index = 0; index < areas.size(); ++index) {
            const auto overlap = frame.intersect(areas[index]);
            const long area = overlap.isEmpty() ? 0 : static_cast<long>(overlap.width()) * overlap.height();
            if (area > largest || (area > 0 && area == largest && areas[index].contains(frame.center()))) {
                monitor = static_cast<int>(index);
                largest = area;
            }
        }
        return monitor;
    }

    void quit_if_idle() {
        if (minimized.empty())
            quit();
    }

    KWinModule windows;
    TQTimer settle;
    std::unordered_map<WId, bool> minimized;
};

int main(int argc, char **argv) {
    if (argc < 2 || argc > 4)
        return 1;

    const std::string_view mode = argv[1];
    if (argc == 2 && mode == "--show-monitor-desktop") {
        TDECmdLineArgs::init(1, argv, "winq4-monitor-desktop", "XPQ4+", "", "");
        KUniqueApplication::addCmdLineOptions();
        if (!KUniqueApplication::start())
            return 0;
        MonitorDesktop application;
        return application.exec();
    }

    if (argc == 2 && (mode == "--reload-shortcuts" || mode == "--reload-fonts")) {
        int application_argc = 1;
        TQApplication application(application_argc, argv);
        if (mode == "--reload-fonts")
            KIPC::sendMessageAll(KIPC::FontChanged);
        else
            KIPC::sendMessageAll(KIPC::SettingsChanged, TDEApplication::SETTINGS_SHORTCUTS);
        return 0;
    }

    if (argc == 2 && mode == "--reload-desktop-behavior") {
        int application_argc = 1;
        TQApplication application(application_argc, argv);
        DCOPClient client;
        if (!client.attach()) {
            std::fputs("Could not connect to the Trinity desktop session.\n", stderr);
            return 1;
        }

        KIPC::sendMessageAll(KIPC::ToolbarStyleChanged);
        const int screen = application.desktop()->primaryScreen();
        TQCString desktop = "kdesktop";
        if (screen != 0)
            desktop.sprintf("kdesktop-screen-%d", screen);
        const TQByteArray arguments;
        client.send(desktop, "KDesktopIface", "configure()", arguments);
        client.send("menuapplet*", "menuapplet", "configure()", arguments);
        client.send("kicker", "kicker", "configureMenubar()", arguments);
        client.send("twin*", "", "reconfigure()", arguments);
        return 0;
    }

    if (argc == 2 && mode == "--desktop-theme") {
        int application_argc = 1;
        TQApplication application(application_argc, argv);
        TDEInstance instance("winq4-trinity-control");
        const TQColorGroup colors = TDEApplication::createApplicationPalette().active();
        const struct { const char *role; TQColor color; } palette[] = {
            {"background", colors.background()}, {"foreground", colors.foreground()},
            {"windowBackground", colors.base()}, {"windowForeground", colors.text()},
            {"buttonBackground", colors.button()}, {"buttonForeground", colors.buttonText()},
            {"selectBackground", colors.highlight()}, {"selectForeground", colors.highlightedText()},
            {"linkColor", colors.link()}
        };
        for (const auto &entry : palette)
            std::printf("%s=%s\n", entry.role, entry.color.name().latin1());
        return 0;
    }

    const std::string_view axis = argc >= 3 ? argv[2] : "";
    if ((argc >= 3 && axis != "vertical" && axis != "horizontal") ||
        (argc == 4 && std::string_view(argv[3]) != "rtl"))
        return 1;

    WId socket = 0;
    const char *end = argv[1] + std::strlen(argv[1]);
    const auto parsed = std::from_chars(argv[1], end, socket);
    if (parsed.ec != std::errc{} || parsed.ptr != end || socket == 0)
        return 1;

    TDECmdLineArgs::init(1, argv, "winq4-trinity-control", "XPQ4+", "", "");
    TDEApplication application(true, true, false);
    ControlInput input;
    std::unique_ptr<TQWidget> control;
    if (axis.empty()) {
        control = std::make_unique<ProgressBar>(input);
    } else {
        TQApplication::setReverseLayout(argc == 4);
        control = std::make_unique<ScrollBar>(input, axis == "vertical" ? TQt::Vertical : TQt::Horizontal);
    }
    QXEmbed::embedClientIntoWindow(control.get(), socket);
    return application.exec();
}

#include "trinity-control.moc"
