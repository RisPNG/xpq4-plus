#include <tdeconfig.h>
#include <tdeglobal.h>
#include <tdestyle.h>
#include <tqapplication.h>
#include <tqevent.h>
#include <tqprogressbar.h>
#include <tqstylefactory.h>
#include <tqstyleplugin.h>

namespace {

const char *const style_key = "winq4-progress";

class ProgressLabels : public TQObject {
public:
    explicit ProgressLabels(TQStyle *style) : TQObject(style) {
        tqApp->installEventFilter(this);
    }

protected:
    bool eventFilter(TQObject *target, TQEvent *event) override {
        if (event->type() == TQEvent::Show || event->type() == TQEvent::Paint)
            hide_percentage(target);
        return false;
    }

private:
    void hide_percentage(TQObject *target) const {
        auto *bar = static_cast<TQProgressBar *>(target->tqt_cast("TQProgressBar"));
        if (!bar || &bar->style() != parent() || !bar->percentageVisible())
            return;

        const bool updates = bar->isUpdatesEnabled();
        bar->setUpdatesEnabled(false);
        bar->setPercentageVisible(false);
        bar->setUpdatesEnabled(updates);
    }
};

} // namespace

class WinQ4ProgressStyle : public TQStylePlugin {
public:
    TQStringList keys() const override {
        return TQStringList(style_key);
    }

    TQStyle *create(const TQString &key) override {
        if (key.lower() != style_key || !tqApp)
            return nullptr;

        TDEConfigGroup settings(TDEGlobal::config(), "General");
        const TQString name = settings.readEntry("WinQ4ProgressBase");
        const TQString default_style = TDEStyle::defaultStyle();
        const TQString base_style = name.isEmpty() || name.lower() == style_key ? default_style : name;
        TQStyle *style = TQStyleFactory::create(base_style);
        if (!style && base_style != default_style)
            style = TQStyleFactory::create(default_style);
        if (style)
            new ProgressLabels(style);
        return style;
    }
};

TQ_EXPORT_PLUGIN(WinQ4ProgressStyle)
