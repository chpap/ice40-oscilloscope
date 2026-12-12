#!/usr/bin/env python3
"""Live VGA screen for the GHDL testbench.

    python3 sim/vga_view.py FIFO [--png FILE]

Reads the picture that sim/tb_top.vhd streams to FIFO (generic VGA_OUT):
records of 2 bytes line number (big endian) + 640 x 3 bytes R, G, B (0..7),
and shows it in a GTK 3 window as the simulation draws it. `make view` runs
both. --png saves each completed frame (also works without a display, with
--headless).
"""
import argparse
import threading

W, H = 640, 480
REC = 2 + 3 * W
LUT = bytes(min(255, v * 255 // 7) for v in range(256))   # 3-bit level -> 8-bit


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("fifo")
    ap.add_argument("--png", help="save every completed frame to this file")
    ap.add_argument("--headless", action="store_true", help="no window (with --png)")
    ap.add_argument("--scale", type=int, default=1)
    args = ap.parse_args()

    import gi
    gi.require_version("GdkPixbuf", "2.0")
    from gi.repository import GdkPixbuf, GLib

    frame = bytearray(W * H * 3)
    state = {"line": -1, "frames": 0, "eof": False, "dirty": False}

    def pixbuf():
        pb = GdkPixbuf.Pixbuf.new_from_bytes(GLib.Bytes.new(bytes(frame)),
                                             GdkPixbuf.Colorspace.RGB, False, 8, W, H, 3 * W)
        if args.scale > 1:
            pb = pb.scale_simple(W * args.scale, H * args.scale, GdkPixbuf.InterpType.NEAREST)
        return pb

    def reader():
        with open(args.fifo, "rb") as f:
            while True:
                rec = f.read(REC)
                if len(rec) < REC:
                    break
                y = rec[0] * 256 + rec[1]
                if y < H:
                    frame[y * 3 * W:(y + 1) * 3 * W] = rec[2:].translate(LUT)
                    state["line"] = y
                    state["dirty"] = True
                    if y == H - 1:
                        state["frames"] += 1
                        if args.png:
                            pixbuf().savev(args.png, "png", [], [])
        state["eof"] = True

    if args.headless:
        reader()
        print(f"vga_view: {state['frames']} frame(s)")
        return

    gi.require_version("Gtk", "3.0")
    from gi.repository import Gtk

    win = Gtk.Window(title="tb_top VGA")
    img = Gtk.Image.new_from_pixbuf(pixbuf())
    win.add(img)
    win.connect("destroy", Gtk.main_quit)
    win.show_all()

    def refresh():
        if state["dirty"]:
            state["dirty"] = False
            img.set_from_pixbuf(pixbuf())
        status = "simulation ended" if state["eof"] else f"line {state['line']}"
        win.set_title(f"tb_top VGA - frame {state['frames']}, {status}")
        return True

    threading.Thread(target=reader, daemon=True).start()
    GLib.timeout_add(100, refresh)
    Gtk.main()


if __name__ == "__main__":
    main()
