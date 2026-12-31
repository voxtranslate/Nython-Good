# Windows x64 build

`Nython-Windows-x64.zip` is `nython.exe` (64-bit, MinGW-w64) with everything it needs: SDL3 / SDL3_ttf / SDL3_image DLLs, the MinGW runtime DLLs, the standard library (`lib\`), the IDE, BusyBox `sh`, examples (including `examples/apps` and `examples/services`) and licences. Unzip anywhere and run `Nython IDE.bat`; see `README-WINDOWS.txt` inside the zip.

- Round 92 build (all five agents' work merged), built with `tools/cross_windows.sh build` (0 warnings).
- SHA-256: `9a55ca92824a97db59001936bf6a4878b687c52eb7d5859fe85bc33e3372553d`
- Run-tested under Wine 9 (64-bit): the IDE starts, psutil's Windows backend and the language suites pass on both engines; not run on a physical Windows machine.
