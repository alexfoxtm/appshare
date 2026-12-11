# The JNI entry classes are called by name from the Go engine library.
-keep class sill.android.embedded.NativeNode { *; }
-keep class sill.android.embedded.NativeInterfaces { *; }
-keepclasseswithmembernames class * {
    native <methods>;
}
