package expo.modules.appsharenetwork

import android.content.Context

/** This app's private preferences. It never opens the native app's `sill` file. */
class SharedPreferencesStore(context: Context) : KeyValueStore {
  private val prefs = context.applicationContext
    .getSharedPreferences(DeviceIdentityPolicy.PREFS, Context.MODE_PRIVATE)

  override fun getString(key: String): String? = prefs.getString(key, null)

  override fun putString(key: String, value: String?) {
    val edit = prefs.edit()
    if (value == null) edit.remove(key) else edit.putString(key, value)
    edit.apply()
  }
}
