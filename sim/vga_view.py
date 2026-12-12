#!/usr/bin/env python3
"""Live VGA screen for the GHDL testbench.

    python3 sim/vga_view.py FIFO [--scale N] [--png FILE] [--headless]
    python3 sim/vga_view.py --check         # can this Python open the window?
    python3 sim/vga_view.py --find-python   # print a Python that can

Reads the picture that sim/tb_top.vhd streams to FIFO (generic VGA_OUT):
records of 2 bytes line number (big endian) + 640 x 3 bytes R, G, B (0..7),
and shows it in a GTK 3 or GTK 4 window (PyGObject) as the simulation draws
it. `make view` runs both. VGA_VIEW_GTK=4 prefers GTK 4 over GTK 3.
--png saves each completed frame; with --headless
no window is opened (only GdkPixbuf is needed then).
"""
import argparse
import glob
import os
import re
import shutil
import subprocess
import sys
import threading

W, H = 640, 480
REC = 2 + 3 * W
LUT = bytes(min(255, v * 255 // 7) for v in range(256))   # 3-bit level -> 8-bit

# Which package provides a missing GObject-introspection namespace.
DEB_PKG = {
    "cairo": "gir1.2-freedesktop", "freetype2": "gir1.2-freedesktop",
    "fontconfig": "gir1.2-freedesktop", "xlib": "gir1.2-freedesktop",
    "GLib": "gir1.2-glib-2.0", "GObject": "gir1.2-glib-2.0",
    "Gio": "gir1.2-glib-2.0", "GModule": "gir1.2-glib-2.0",
    "GdkPixbuf": "gir1.2-gdkpixbuf-2.0", "Pango": "gir1.2-pango-1.0",
    "PangoCairo": "gir1.2-pango-1.0", "HarfBuzz": "gir1.2-harfbuzz-0.0",
    "Atk": "gir1.2-atk-1.0", "Graphene": "gir1.2-graphene-1.0",
    "Gtk": "gir1.2-gtk-3.0", "Gdk": "gir1.2-gtk-3.0",
}
BREW_PKG = {
    "cairo": "gobject-introspection", "freetype2": "gobject-introspection",
    "fontconfig": "gobject-introspection", "xlib": "gobject-introspection",
    "GLib": "glib", "GObject": "glib", "Gio": "glib", "GModule": "glib",
    "GdkPixbuf": "gdk-pixbuf", "Pango": "pango", "PangoCairo": "pango",
    "HarfBuzz": "harfbuzz", "Graphene": "graphene", "Gtk": "gtk+3", "Gdk": "gtk+3",
}


def load_gi(window=True):
    """Import PyGObject: GdkPixbuf and GLib, and Gtk (3 preferred, else 4)
    when a window is needed. Raises ImportError or ValueError."""
    import gi
    gi.require_version("GdkPixbuf", "2.0")
    from gi.repository import GdkPixbuf, GLib
    if not window:
        return GdkPixbuf, GLib, None
    # VGA_VIEW_GTK=4 tries GTK 4 first (default: GTK 3, then GTK 4)
    order = ("4.0", "3.0") if os.environ.get("VGA_VIEW_GTK") == "4" else ("3.0", "4.0")
    for version in order:
        try:
            gi.require_version("Gtk", version)
            break
        except ValueError:
            pass
    else:
        raise ValueError("Namespace Gtk not available (neither GTK 3 nor GTK 4)")
    from gi.repository import Gtk
    return GdkPixbuf, GLib, Gtk


def install_hint(error):
    """Explain what is missing and how to install it, for this platform."""
    py = f"{sys.executable} (Python {sys.version.split()[0]})"
    lines = [
        "vga_view: the live VGA window needs PyGObject (the 'gi' module) with GTK 3 or 4",
        f"for the Python that runs it: {py}.",
        f"Problem: {error}",
    ]
    m = re.search(r"[Nn]amespace '?(\w+)'?", str(error))
    missing = m.group(1) if m else None
    mac = sys.platform == "darwin"
    if missing and missing != "gi":
        pkg = (BREW_PKG if mac else DEB_PKG).get(missing)
        if pkg:
            where = "Homebrew package" if mac else "Debian/Ubuntu package"
            lines.append(f"The missing '{missing}' typelib is in the {where} {pkg}.")
    brew = [
        "  macOS (Homebrew): brew install pygobject3 gtk+3      (or gtk4)",
        "                    make view PYTHON=$(brew --prefix)/bin/python3",
    ]
    linux = [
        "  Debian/Ubuntu:    sudo apt install python3-gi gir1.2-gtk-3.0 gir1.2-freedesktop",
        "  Fedora:           sudo dnf install python3-gobject gtk3",
        "  Arch:             sudo pacman -S python-gobject gtk3",
    ]
    lines.append("Install it with one of:")
    lines += brew + linux if mac else linux + brew
    lines += [
        "These packages are for the system (or Homebrew) Python. In a venv or another Python,",
        "pip install PyGObject also works once GTK and gobject-introspection are installed",
        "(macOS: brew install gtk+3 gobject-introspection cairo pkgconf).",
        "If the typelibs are somewhere unusual, point GI_TYPELIB_PATH at them, e.g.",
        "  GI_TYPELIB_PATH=$(brew --prefix)/lib/girepository-1.0",
    ]
    return "\n".join(lines)


def check():
    """None if this Python can open the window, else the error."""
    try:
        load_gi(window=True)
    except (ImportError, ValueError) as e:
        return e
    return None


def candidate_pythons():
    """Other Python 3 interpreters that may have PyGObject (Homebrew, system)."""
    dirs = os.environ.get("PATH", "").split(os.pathsep)
    dirs += ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
    brew = shutil.which("brew")
    if brew:
        try:
            prefix = subprocess.run([brew, "--prefix"], capture_output=True, text=True,
                                    timeout=20).stdout.strip()
            if prefix:
                dirs.insert(0, os.path.join(prefix, "bin"))
        except (OSError, subprocess.SubprocessError):
            pass
    found = []
    for d in dirs:
        names = [os.path.join(d, "python3")]
        names += sorted(glob.glob(os.path.join(d, "python3.[0-9]*")), reverse=True)
        for p in names:
            if re.search(r"python3(\.\d+)?$", p) and os.access(p, os.X_OK):
                real = os.path.realpath(p)
                if real not in (os.path.realpath(f) for f in found) \
                        and real != os.path.realpath(sys.executable):
                    found.append(p)
    return found


def find_python():
    """Print a Python that can open the window (this one if possible)."""
    error = check()
    if error is None:
        print(sys.executable)
        return 0
    for p in candidate_pythons():
        try:
            ok = subprocess.run([p, os.path.abspath(__file__), "--check", "--quiet"],
                                capture_output=True, timeout=60).returncode == 0
        except (OSError, subprocess.SubprocessError):
            ok = False
        if ok:
            print(f"vga_view: {sys.executable} has no PyGObject/GTK, using {p}",
                  file=sys.stderr)
            print(p)
            return 0
    print(install_hint(error), file=sys.stderr)
    return 1


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("fifo", nargs="?")
    ap.add_argument("--png", help="save every completed frame to this file")
    ap.add_argument("--headless", action="store_true", help="no window (use with --png)")
    ap.add_argument("--scale", type=int, default=1)
    ap.add_argument("--check", action="store_true", help="exit 0 if the window can be used")
    ap.add_argument("--quiet", action="store_true", help="with --check: no message")
    ap.add_argument("--find-python", action="store_true",
                    help="print a Python interpreter that can open the window")
    args = ap.parse_args()

    if args.find_python:
        return find_python()
    if args.check:
        error = check()
        if error is not None and not args.quiet:
            print(install_hint(error), file=sys.stderr)
        return 0 if error is None else 1
    if not args.fifo:
        ap.error("FIFO is required")

    try:
        GdkPixbuf, GLib, Gtk = load_gi(window=not args.headless)
    except (ImportError, ValueError) as e:
        print(install_hint(e), file=sys.stderr)
        return 1

    frame = bytearray(W * H * 3)
    state = {"line": -1, "frames": 0, "open": False, "eof": False, "dirty": False}

    def pixbuf():
        pb = GdkPixbuf.Pixbuf.new_from_bytes(GLib.Bytes.new(bytes(frame)),
                                             GdkPixbuf.Colorspace.RGB, False, 8, W, H, 3 * W)
        if args.scale > 1:
            pb = pb.scale_simple(W * args.scale, H * args.scale, GdkPixbuf.InterpType.NEAREST)
        return pb

    def reader():
        with open(args.fifo, "rb") as f:          # waits for the simulation to open it
            state["open"] = True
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
        return 0

    gtk4 = Gtk.get_major_version() >= 4
    if not (Gtk.init_check() if gtk4 else Gtk.init_check(sys.argv)[0]):
        print("vga_view: cannot open a display for the window", file=sys.stderr)
        return 1

    win = Gtk.Window(title="tb_top VGA")
    if gtk4:
        from gi.repository import Gdk
        pic = Gtk.Picture()
        pic.set_size_request(W * args.scale, H * args.scale)
        win.set_child(pic)
        loop = GLib.MainLoop()
        win.connect("close-request", lambda w: loop.quit())

        def show():
            pic.set_paintable(Gdk.MemoryTexture.new(W, H, Gdk.MemoryFormat.R8G8B8,
                                                    GLib.Bytes.new(bytes(frame)), 3 * W))
        win.present()
        run = loop.run
    else:
        img = Gtk.Image()
        win.add(img)
        win.connect("destroy", Gtk.main_quit)

        def show():
            img.set_from_pixbuf(pixbuf())
        win.show_all()
        run = Gtk.main
    show()

    def refresh():
        if state["dirty"]:
            state["dirty"] = False
            show()
        if state["eof"]:
            status = "simulation ended"
        elif not state["open"]:
            status = "waiting for the simulation"
        else:
            status = f"line {state['line']}"
        win.set_title(f"tb_top VGA (GTK {Gtk.get_major_version()}) - frame {state['frames']}, {status}")
        return True

    threading.Thread(target=reader, daemon=True).start()
    GLib.timeout_add(100, refresh)
    run()
    return 0


if __name__ == "__main__":
    sys.exit(main())
