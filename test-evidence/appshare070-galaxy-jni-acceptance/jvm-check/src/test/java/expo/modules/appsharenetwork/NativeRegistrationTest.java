package expo.modules.appsharenetwork;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

import java.lang.reflect.Method;
import java.lang.reflect.Modifier;
import org.junit.Test;
import sill.android.embedded.NativeNode;

/**
 * Load-only smoke, offline and typed: proves the JNI entry surface is declared
 * exactly as the Go engine expects, and that merely resolving the class does
 * not run any library loader.
 *
 * <p>It deliberately never calls {@code NativeNode.load()}: executing the live
 * loader is out of scope for this lane. The .so side of the contract is checked
 * statically with llvm-nm/llvm-readelf instead.
 */
public final class NativeRegistrationTest {
  @Test
  public void theCallEntryIsAPublicStaticNativeStringToString() throws Exception {
    Method call = NativeNode.class.getDeclaredMethod("call", String.class);
    assertTrue(Modifier.isNative(call.getModifiers()));
    assertTrue(Modifier.isStatic(call.getModifiers()));
    assertTrue(Modifier.isPublic(call.getModifiers()));
    assertEquals(String.class, call.getReturnType());
  }

  @Test
  public void thereIsNoStaticInitializerSoClassLoadDoesNotLoadTheLibrary() throws Exception {
    // If the class had a static initializer calling System.loadLibrary, this
    // forced initialization would throw UnsatisfiedLinkError on the JVM.
    Class.forName(NativeNode.class.getName(), true, NativeNode.class.getClassLoader());
    boolean hasClinit = false;
    for (Method method : NativeNode.class.getDeclaredMethods()) {
      if (method.getName().equals("<clinit>")) hasClinit = true;
    }
    assertFalse(hasClinit);
  }

  @Test
  public void loadExistsButIsNotCalled() throws Exception {
    Method load = NativeNode.class.getDeclaredMethod("load");
    assertTrue(Modifier.isStatic(load.getModifiers()));
    assertTrue(Modifier.isPublic(load.getModifiers()));
  }
}
