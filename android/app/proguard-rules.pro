# Flutter and its plugins ship their own consumer rules. Add app-specific
# keep rules here only when a release-build verification proves they are
# required.

# Keep readable class names until an Android release smoke test covers the
# plugin stack (SQLite/JNI, PDF, audio and foreground service) under R8.
-dontobfuscate

# PDFBox references an optional JPEG 2000 decoder. Text extraction does not
# use this path, so R8 can safely ignore the missing optional dependency.
-dontwarn com.gemalto.jp2.JP2Decoder
