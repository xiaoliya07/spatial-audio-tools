# ADM encoding runtime

Imported from `/Users/lichongxuan/Desktop/DAR/work/app/ADM2JOC.app/Contents/Resources`
for the ADM BWF rendering page. Contains the supplied engine, Wine, and initialized
prefix template. `wine/share/wine/wine.inf` was restored from the matching local
Wine Staging 11.18 installation (mtime 1792509869) because the source bundle omitted it.

The application copies the prefix to a unique temporary directory for each batch,
repairs its system32 link to the bundled Wine DLLs, and removes it after stopping
that prefix's Wine server. Source runtime and license files are used unchanged.
No paths to the original ADM2JOC application are used at runtime.

Integration: ADMEncodingEngine.swift, ADMEncodingModel.swift, ADMEncodingView.swift.
Smoke check (run from repository root):

    xcrun swiftc -swift-version 6 'Spatial Audio Tools/ADMEncodingEngine.swift' 'Spatial Audio Tools/ADMEncodingFormat.swift' Tests/ADMEncodingSmoke.swift -o /tmp/ADMEncodingSmoke
    /tmp/ADMEncodingSmoke "$PWD/build/Spatial Audio Tools.app/Contents/Resources/ADMEncoder" /path/to/adm_6obj.wav /path/to/bed_714_proper.wav

The smoke fixture directory also needs stereo.wav, surround_51.wav, and surround_71.wav.
