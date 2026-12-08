#include <dlfcn.h>

#include <kpanelapplet.h>
#include <tqapplication.h>
#include <tqevent.h>
#include <tqstyle.h>
#include <tqwidgetlist.h>

class StartButtonApplet : public KPanelApplet {
public:
    StartButtonApplet(TQWidget *parent, const TQString &config)
        : KPanelApplet(config, Normal, 0, parent), container(parent->parentWidget()) {
        if (!set_arrow)
            return;

        tqApp->installEventFilter(this);
        TQWidgetList *widgets = tqApp->allWidgets();
        for (TQWidget *widget = widgets->first(); widget; widget = widgets->next())
            hide_start_arrow(widget);
        delete widgets;
    }

    ~StartButtonApplet() override {
        if (set_arrow && tqApp)
            tqApp->removeEventFilter(this);
        if (kicker)
            dlclose(kicker);
    }

    int widthForHeight(int) const override { return -container_extent(); }
    int heightForWidth(int) const override { return -container_extent(); }

protected:
    bool eventFilter(TQObject *target, TQEvent *event) override {
        if (event->type() == TQEvent::Show)
            hide_start_arrow(target);
        return false;
    }

private:
    using SetArrow = void (*)(void *, bool);
    void *kicker = dlopen("libkickermain.so.1", RTLD_LAZY | RTLD_NOLOAD);
    SetArrow set_arrow = kicker
        ? reinterpret_cast<SetArrow>(dlsym(kicker, "_ZN11PanelButton12setDrawArrowEb"))
        : nullptr;
    TQWidget *container;

    void hide_start_arrow(TQObject *target) const {
        if (target->inherits("KButton")) {
            if (void *button = target->tqt_cast("PanelButton"))
                set_arrow(button, false);
        }
    }

    int container_extent() const {
        // Kicker adds a one-pixel margin and the visible handle to every applet.
        auto *handle = static_cast<TQWidget *>(container->child(nullptr, "AppletHandle", false));
        return 1 + (handle && handle->isVisibleTo(container)
            ? handle->style().pixelMetric(TQStyle::PM_DockWindowHandleExtent, handle) : 0);
    }
};

extern "C" KPanelApplet *init(TQWidget *parent, const TQString &config) {
    return new StartButtonApplet(parent, config);
}
