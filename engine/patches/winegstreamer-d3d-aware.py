#!/usr/bin/env python3
"""Lets MaPC turn off Direct3D output of Wine's Media Foundation video decoders, per program.

Wine's H.264/WMV decoder (dlls/winegstreamer/video_decoder.c) says it is D3D-aware (MF_SA_D3D_AWARE,
MF_SA_D3D11_AWARE). A game that hands it a D3D11 device then gets every frame as an NV12 texture. On a Mac
those textures stay empty: Unreal Engine games that draw a character from a video (Drunken Goddess Reflux,
Steam 4150720) show nothing where she should be. With both attributes FALSE the decoder delivers frames in
system memory and the game uploads them itself, which works.

After this patch the decoder reads a DWORD `D3DAwareDecoders` (0 = off) from
    HKCU\\Software\\Wine\\MediaFoundation                       (every program)
    HKCU\\Software\\Wine\\AppDefaults\\<program.exe>\\MediaFoundation  (one program; wins)
Without either value nothing changes. MacadeKit's `MediaFoundationVideo` sets it for the games that need it.

Usage: winegstreamer-d3d-aware.py <wine source dir>. Edits in place; fails if the code isn't as expected.
"""
import sys
from pathlib import Path

MARK = "mapc_d3d_aware"

HELPER = r'''
/* MaPC: D3D-aware decoding can be turned off per program (engine/patches/winegstreamer-d3d-aware.py). */
static BOOL mapc_read_d3d_aware(const WCHAR *key, BOOL aware)
{
    DWORD value, type, size = sizeof(value);
    HKEY hkey;

    if (RegOpenKeyExW(HKEY_CURRENT_USER, key, 0, KEY_QUERY_VALUE, &hkey)) return aware;
    if (!RegQueryValueExW(hkey, L"D3DAwareDecoders", NULL, &type, (BYTE *)&value, &size)
            && type == REG_DWORD && size == sizeof(value))
        aware = !!value;
    RegCloseKey(hkey);
    return aware;
}

static BOOL mapc_d3d_aware(void)
{
    static const WCHAR prefix[] = L"Software\\Wine\\AppDefaults\\", suffix[] = L"\\MediaFoundation";
    WCHAR path[MAX_PATH], key[MAX_PATH + ARRAY_SIZE(prefix) + ARRAY_SIZE(suffix)], *name;
    BOOL aware = mapc_read_d3d_aware(L"Software\\Wine\\MediaFoundation", TRUE);
    DWORD len = GetModuleFileNameW(NULL, path, ARRAY_SIZE(path));

    if (len && len < ARRAY_SIZE(path))
    {
        name = wcsrchr(path, '\\');
        name = name ? name + 1 : path;
        wcscpy(key, prefix);
        wcscat(key, name);
        wcscat(key, suffix);
        aware = mapc_read_d3d_aware(key, aware);
    }
    if (!aware) TRACE("D3D-aware decoding turned off for %s.\n", debugstr_w(path));
    return aware;
}

'''


def replace_once(text, old, new, what):
    n = text.count(old)
    if n != 1:
        sys.exit(f"winegstreamer patch: expected 1 {what}, found {n}")
    return text.replace(old, new)


def main():
    src = Path(sys.argv[1]) / "dlls/winegstreamer"
    vd = src / "video_decoder.c"
    text = vd.read_text()
    if MARK in text:
        return
    text = replace_once(text, '#include "wine/debug.h"\n', '#include "wine/debug.h"\n#include "winreg.h"\n',
                        "wine/debug.h include")
    anchor = "static HRESULT video_decoder_create_with_types("
    text = replace_once(text, anchor, HELPER.lstrip("\n") + anchor, "video_decoder_create_with_types")
    text = replace_once(text, "&MF_SA_D3D_AWARE, TRUE)", "&MF_SA_D3D_AWARE, mapc_d3d_aware())", "MF_SA_D3D_AWARE")
    text = replace_once(text, "&MF_SA_D3D11_AWARE, TRUE)", "&MF_SA_D3D11_AWARE, mapc_d3d_aware())", "MF_SA_D3D11_AWARE")
    vd.write_text(text)

    mk = src / "Makefile.in"
    lines = mk.read_text().splitlines(keepends=True)
    hits = [i for i, l in enumerate(lines) if l.startswith("IMPORTS") and "=" in l]
    if len(hits) != 1:
        sys.exit("winegstreamer patch: no single IMPORTS line in Makefile.in")
    if "advapi32" not in lines[hits[0]]:
        lines[hits[0]] = lines[hits[0]].rstrip("\n") + " advapi32\n"
    mk.write_text("".join(lines))


if __name__ == "__main__":
    main()
