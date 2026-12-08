import sys

from Xlib import X, Xatom, display, error
from Xlib.ext import ge, xinput
from Xlib.protocol import event, rq


connection = display.Display()
screen = connection.get_default_screen()
root = connection.screen().root
lease = connection.intern_atom(f"_WINQ4_WINDOW_DRAG_S{screen}")

if sys.argv[1:] == ["--status"]:
    print("running" if connection.get_selection_owner(lease) != X.NONE else "stopped")
    connection.close()
    sys.exit()

moveresize = connection.intern_atom("_NET_WM_MOVERESIZE")
support = connection.intern_atom("_NET_SUPPORTING_WM_CHECK")
MOVE = 8
CANCEL = 11
button_masks = {1: X.Button1Mask, 2: X.Button2Mask, 3: X.Button3Mask,
                4: X.Button4Mask, 5: X.Button5Mask}
input_opcode = connection.query_extension(xinput.extname).major_opcode
xinput.XIQueryVersion(display=connection.display, opcode=input_opcode, major_version=2, minor_version=2)
connection.ge_add_event_data(input_opcode, xinput.RawButtonRelease,
                             rq.Struct(rq.Card16("deviceid"), rq.Card32("time"), rq.Card32("detail")))
root.xinput_select_events([(xinput.AllMasterDevices, xinput.RawButtonReleaseMask)])
root.change_attributes(event_mask=X.SubstructureNotifyMask)
holder = root.create_window(0, 0, 1, 1, 0, 0, X.InputOnly, X.CopyFromParent)
holder.set_selection_owner(lease, X.CurrentTime)
connection.sync()


def cancel_move(window):
    try:
        manager = root.get_full_property(support, Xatom.WINDOW)
        if manager is None or not len(manager.value):
            return
        wm = connection.create_resource_object("window", manager.value[0])
        if not any(value.casefold() == "twin" for value in wm.get_wm_class() or ()):
            return
        root.send_event(
            event.ClientMessage(window=window, client_type=moveresize,
                                data=(32, [0, 0, CANCEL, 0, 1])),
            event_mask=X.SubstructureRedirectMask | X.SubstructureNotifyMask,
        )
        connection.flush()
    except error.BadWindow:
        pass


pending = None
try:
    while True:
        request = connection.next_event()
        if request.type == X.SelectionClear and request.atom == lease:
            break
        if (pending is not None and request.type == ge.GenericEventCode and
            request.extension == input_opcode and request.evtype == xinput.RawButtonRelease):
            button, window = pending
            if request.data.detail == button and not root.query_pointer().mask & button_masks[button]:
                pending = None
                cancel_move(window)
            continue
        if request.type != X.ClientMessage or request.client_type != moveresize:
            continue
        data_format, data = request.data
        if data_format != 32:
            continue
        if data[2] == CANCEL:
            if pending is not None and pending[1] == request.window:
                pending = None
            continue
        pending = None
        button = data[3]
        if data[2] != MOVE or button not in button_masks:
            continue
        if root.query_pointer().mask & button_masks[button]:
            pending = (button, request.window)
        else:
            cancel_move(request.window)
finally:
    connection.close()
