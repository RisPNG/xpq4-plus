#include <kipc.h>
#include <qxembed.h>
#include <tqapplication.h>
#include <tdeapplication.h>
#include <tdecmdlineargs.h>
#include <tqprogressbar.h>
#include <tqscrollbar.h>
#include <tqsocketnotifier.h>

#include <cerrno>
#include <charconv>
#include <cstdio>
#include <cstring>
#include <memory>
#include <string>
#include <string_view>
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

int main(int argc, char **argv) {
    if (argc < 2 || argc > 4)
        return 1;

    const std::string_view mode = argv[1];
    if (argc == 2 && (mode == "--reload-shortcuts" || mode == "--reload-fonts")) {
        int application_argc = 1;
        TQApplication application(application_argc, argv);
        if (mode == "--reload-fonts")
            KIPC::sendMessageAll(KIPC::FontChanged);
        else
            KIPC::sendMessageAll(KIPC::SettingsChanged, TDEApplication::SETTINGS_SHORTCUTS);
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

    TDECmdLineArgs::init(1, argv, "winq4-trinity-control", "WinQ4", "", "");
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
