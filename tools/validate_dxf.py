"""Audits DXF files with ezdxf and prints any errors.

Usage: python tools/validate_dxf.py file.dxf [...]
Exit code is non-zero if any file has unrecoverable errors.
"""
import sys

import ezdxf
from ezdxf import recover


def main(paths):
    failed = False
    for p in paths:
        try:
            doc = ezdxf.readfile(p)
        except ezdxf.DXFStructureError as e:
            print(f"{p}: STRUCTURE ERROR {e}")
            failed = True
            continue
        auditor = doc.audit()
        try:
            _, rec = recover.readfile(p)
            rec_errors = len(rec.errors)
        except ezdxf.DXFStructureError:
            rec_errors = "n/a"
        print(f"{p}: version={doc.dxfversion} entities={len(doc.modelspace())} "
              f"errors={len(auditor.errors)} fixes={len(auditor.fixes)} recover_errors={rec_errors}")
        for e in auditor.errors:
            print("  ERROR", e.code, e.message)
        for f in auditor.fixes:
            print("  FIX", f.code, f.message)
        failed |= bool(auditor.errors)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
