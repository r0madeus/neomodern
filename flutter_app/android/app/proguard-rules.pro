# Keep Neomodern platform channels, Media3 audio bridge, and QR scanner classes.
-keep class io.github.r0madeus.neomodern.** { *; }

# Keep Media3 / ExoPlayer classes referenced via reflection.
-keep class androidx.media3.** { *; }

# Keep ZXing barcode scanner classes.
-keep class com.journeyapps.barcodescanner.** { *; }
-keep class com.google.zxing.** { *; }

# Keep Flutter Rust Bridge / JNA native bindings.
-keep class com.sun.jna.** { *; }
-keep class * implements com.sun.jna.** { *; }
-dontwarn com.sun.jna.**
-dontwarn java.awt.**
