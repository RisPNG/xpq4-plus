#include <qxembed.h>
#include <tdeapplication.h>
#include <tdecmdlineargs.h>
#include <tqprogressbar.h>
#include <tqsocketnotifier.h>

#include <cerrno>
#include <charconv>
#include <cstring>
#include <string>
#include <unistd.h>

class ProgressBar : public TQProgressBar {
    TQ_OBJECT

public:
    ProgressBar() : TQProgressBar(100), input(STDIN_FILENO, TQSocketNotifier::Read) {
        setCenterIndicator(true);
        setMinimumHeight(sizeHint().height());
        setProgress(0);
        connect(&input, TQ_SIGNAL(activated(int)), this, TQ_SLOT(read_progress()));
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
    void read_progress() {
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
            int percentage = 0;
            const char *end = updates.data() + newline;
            const auto parsed = std::from_chars(updates.data() + start, end, percentage);
            if (parsed.ec == std::errc{} && parsed.ptr == end && percentage >= 0 && percentage <= 100)
                setProgress(percentage);
            start = newline + 1;
        }
        updates.erase(0, start);
    }

private:
    TQSocketNotifier input;
    std::string updates;
};

int main(int argc, char **argv) {
    if (argc != 2)
        return 1;

    WId socket = 0;
    const char *end = argv[1] + std::strlen(argv[1]);
    const auto parsed = std::from_chars(argv[1], end, socket);
    if (parsed.ec != std::errc{} || parsed.ptr != end || socket == 0)
        return 1;

    TDECmdLineArgs::init(1, argv, "winq4-trinity-progress", "WinQ4", "", "");
    TDEApplication application(true, true, false);
    ProgressBar progress;
    QXEmbed::embedClientIntoWindow(&progress, socket);
    return application.exec();
}

#include "trinity-progress.moc"
