import 'dart:ffi' as ffi;
import 'dart:io';

/// Opens the library that holds the engine, which each platform keeps in a
/// different place: Android loads it by name, Windows has it in a DLL next to
/// the program, and elsewhere it is part of the running process.
ffi.DynamicLibrary openEngineLibrary() {
  if (Platform.isAndroid) return ffi.DynamicLibrary.open('libengine.so');
  if (Platform.isWindows) return ffi.DynamicLibrary.open('engine.dll');
  return ffi.DynamicLibrary.process();
}
