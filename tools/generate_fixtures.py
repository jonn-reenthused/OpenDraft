"""Generates DXF fixtures for OpenDraft tests using ezdxf.

Usage: python tools/generate_fixtures.py   (requires `pip install ezdxf`)
"""
import math
import pathlib

import ezdxf
from ezdxf import units

OUT = pathlib.Path(__file__).parent / "fixtures"
OUT.mkdir(exist_ok=True)


def populate(doc, legacy=False):
    doc.units = units.MM
    doc.layers.add("Walls", color=1)
    doc.layers.add("Electrical", color=5, linetype="DASHED")
    hidden = doc.layers.add("Hidden", color=3)
    hidden.off()
    frozen = doc.layers.add("Frozen", color=4)
    frozen.freeze()
    locked = doc.layers.add("Locked", color=6)
    locked.lock()
    if not legacy:
        doc.appids.add("ROVERTEST")

    msp = doc.modelspace()
    line = msp.add_line((0, 0), (100, 0), dxfattribs={"layer": "Walls"})
    if not legacy:
        line.set_xdata("ROVERTEST", [(1000, "hello"), (1040, 3.25)])
        line.dxf.true_color = ezdxf.rgb2int((10, 20, 30))
    msp.add_line((100, 0), (100, 50), dxfattribs={"layer": "Walls", "color": 2})
    msp.add_circle((50, 25), 10, dxfattribs={"layer": "Electrical"})
    msp.add_arc((0, 0), 20, 0, 90)
    msp.add_point((5, 5))
    msp.add_text("Hello OpenDraft", dxfattribs={"height": 2.5, "insert": (10, 60)})
    if legacy:
        msp.add_polyline2d([(0, 100), (10, 100), (10, 110)], close=True)
    else:
        msp.add_lwpolyline([(0, 100, 0, 0, 0.5), (10, 100), (10, 110)], format="xyseb", close=True)
        msp.add_ellipse((200, 0), major_axis=(30, 0), ratio=0.5, start_param=0, end_param=math.pi)
        msp.add_spline([(0, 200), (10, 220), (30, 220), (40, 200)])
        msp.add_mtext("Multi\\Pline", dxfattribs={"insert": (0, 300)})
        hatch = msp.add_hatch(color=2)
        hatch.paths.add_polyline_path([(300, 0), (320, 0), (320, 20), (300, 20)], is_closed=True)
        # Arc with flipped extrusion (OCS -Z).
        msp.add_arc((10, 10), 5, 0, 90, dxfattribs={"extrusion": (0, 0, -1)})

    blk = doc.blocks.new("DOOR", base_point=(0, 0))
    blk.add_line((0, 0), (0, 900))
    blk.add_arc((0, 0), 900, 0, 90)
    blk.add_attdef("TAG", (0, -100), dxfattribs={"height": 50})
    ref = msp.add_blockref("DOOR", (500, 500), dxfattribs={"rotation": 90, "xscale": 0.5, "yscale": 0.5})
    ref.add_auto_attribs({"TAG": "D1"})


def write_png(path, w, h):
    """A small gradient PNG (RGB) without third-party libraries."""
    import struct
    import zlib

    raw = b"".join(b"\x00" + b"".join(bytes([(x * 4) % 256, (y * 5) % 256, 128]) for x in range(w)) for y in range(h))

    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)

    data = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
    data += chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")
    path.write_bytes(data)


def write_pdf(path):
    """A one-page A4 PDF with a blue frame and a diagonal line."""
    c = b"0 0 1 RG 4 w 50 50 495 742 re S 50 50 m 545 792 l S"
    objs = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R >>",
        b"<< /Length %d >>\nstream\n" % len(c) + c + b"\nendstream",
    ]
    out = b"%PDF-1.4\n"
    offsets = []
    for i, o in enumerate(objs):
        offsets.append(len(out))
        out += b"%d 0 obj\n" % (i + 1) + o + b"\nendobj\n"
    xref = len(out)
    out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1)
    out += b"".join(b"%010d 00000 n \n" % o for o in offsets)
    out += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, xref)
    path.write_bytes(out)


def main():
    doc = ezdxf.new("R2013", setup=True)
    populate(doc)
    doc.saveas(OUT / "ezdxf_r2013.dxf")
    doc.saveas(OUT / "ezdxf_r2013_binary.dxf", fmt="bin")

    hatch_doc = ezdxf.new("R2018", setup=True)
    msp = hatch_doc.modelspace()
    # Edge path: 100x50 rectangle whose top edge is a clockwise half-circle bulging down.
    h = msp.add_hatch(color=3)
    h.set_pattern_fill("ANSI31", scale=1.0)
    ep = h.paths.add_edge_path()
    ep.add_line((0, 0), (100, 0))
    ep.add_line((100, 0), (100, 50))
    ep.add_arc((50, 50), 50, 180, 360, ccw=False)
    ep.add_line((0, 50), (0, 0))
    # Edge path with a full ellipse.
    h2 = msp.add_hatch(color=1)
    ep2 = h2.paths.add_edge_path()
    ep2.add_ellipse((300, 0), major_axis=(40, 0), ratio=0.5)
    hatch_doc.saveas(OUT / "ezdxf_hatch.dxf")

    # External references: a child drawing and a host that attaches it,
    # with an XCLIP on the reference, an image, and a PDF underlay.
    child = ezdxf.new("R2013", setup=True)
    child.layers.add("Walls", color=1)
    cm = child.modelspace()
    cm.add_lwpolyline([(0, 0), (1000, 0), (1000, 600), (0, 600)], close=True, dxfattribs={"layer": "Walls"})
    cm.add_circle((500, 300), 100)
    child.saveas(OUT / "xref_child.dxf")

    host = ezdxf.new("R2013", setup=True)
    host.add_xref_def("xref_child.dxf", "CHILD")
    ref = host.modelspace().add_blockref("CHILD", (2000, 0))
    from ezdxf import xclip
    xclip.XClip(ref).set_block_clipping_path([(0, 0), (500, 600)])
    img_def = host.add_image_def("plan.png", size_in_pixel=(64, 48))
    host.modelspace().add_image(img_def, insert=(0, -100), size_in_units=(64, 48))
    pdf_def = host.add_underlay_def("sheet.pdf", fmt="pdf", name="1")
    host.modelspace().add_underlay(pdf_def, insert=(0, -500), scale=(2, 2, 1))
    host.saveas(OUT / "xref_host.dxf")
    write_png(OUT / "plan.png", 64, 48)
    write_pdf(OUT / "sheet.pdf")

    r12 = ezdxf.new("R12", setup=True)
    populate(r12, legacy=True)
    r12.saveas(OUT / "ezdxf_r12.dxf")
    print("fixtures written to", OUT)


if __name__ == "__main__":
    main()
