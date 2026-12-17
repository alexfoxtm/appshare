"""Move SOURCE to DESTINATION, failing instead of replacing an existing path."""
import ctypes
import os
import sys

if len(sys.argv) != 3:
    raise SystemExit("usage: rename-exclusive.py SOURCE DESTINATION")
rename = ctypes.CDLL(None, use_errno=True).renamex_np
rename.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint)
rename.restype = ctypes.c_int
if rename(os.fsencode(sys.argv[1]), os.fsencode(sys.argv[2]), 0x00000004):  # RENAME_EXCL
    status = ctypes.get_errno()
    raise OSError(status, os.strerror(status))
