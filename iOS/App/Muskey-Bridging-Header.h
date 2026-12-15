// C and C++ shims of the audio engine, exposed to Swift.
// The engine adds its headers here (Rubber Band, Essentia key and tempo).
#include "../Engine/ios_engine.h"
#include "../../Sources/ekshim.h"
// LAME, which writes the MP3 files of Share and Save in the Session screen. The path is relative, like the ones above,
// so that the test targets, which read this header through the app's module, find it without a search path.
#include "../../vendor/lame-ios/iphoneos/include/lame/lame.h"
// The embedded Python that runs yt-dlp.
#include "Links/PythonBridge.h"
