package android.database

import java.io.Closeable

/** The metadata surface the picker reads, closeable so `use` works as on Android. */
interface Cursor : Closeable {
  fun moveToFirst(): Boolean
  fun getColumnIndex(column: String): Int
  fun isNull(index: Int): Boolean
  fun getString(index: Int): String?
  fun getLong(index: Int): Long
}
