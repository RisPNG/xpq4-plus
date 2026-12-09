case ${BROWSER:-} in
    ""|/usr/bin/vivaldi-stable)
        export BROWSER="$LIBEXEC/trinity-shortcut-helper"
        ;;
esac
