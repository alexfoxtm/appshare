package sill.android.embedded;

/**
 * Synchronous JNI entry. Call {@link #load()} once on a background thread before {@link #call}.
 * There is no static initializer, so a missing library does not crash class load.
 */
public final class NativeNode {
    private static boolean loaded;

    private NativeNode() {}

    public static synchronized void load() {
        if (loaded) return;
        System.loadLibrary("appshare_net");
        loaded = true;
    }

    public static native String call(String request);
}
