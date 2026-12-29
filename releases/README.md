# Windows x64 build

`Nython-Windows-x64.zip` is `nython.exe` (64-bit, MinGW-w64) with everything it needs: SDL3 / SDL3_ttf / SDL3_image DLLs, the MinGW runtime DLLs, the standard library (`lib\`), the IDE, BusyBox `sh`, examples and licences. Unzip anywhere and run `Nython IDE.bat`; see `README-WINDOWS.txt` inside the zip.

- Built from commit `d82108b` with `tools/cross_windows.sh build` (0 warnings).
- SHA-256: `310fd5e0319e24f6ec31a6c599e55c20cb4e64e60d8ad6faa0800dbcb2f7113d`
- Run-tested under Wine 9 (64-bit); not run on a physical Windows machine.
- To use only the SDL3 development files for compiling with Code::Blocks (`C:\SDL3`), build them with `tools/cross_windows.sh deps`.
