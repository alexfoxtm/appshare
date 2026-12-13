# The native Go bridge uses the JVM's name-based JNI method binding.
-keep class sill.android.embedded.NativeNode {
    public static native java.lang.String call(java.lang.String);
}
-keep class sill.android.embedded.NativeInterfaces {
    private static native boolean publish(java.lang.String);
}

# The sign-in page calls this from JavaScript. R8 cannot see that call.
-keepclassmembers class sill.android.ScreenSignInHost$Bridge {
    @android.webkit.JavascriptInterface <methods>;
}

# Keep line numbers so crash reports from users stay readable.
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile
