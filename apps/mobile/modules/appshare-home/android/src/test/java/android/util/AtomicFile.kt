package android.util

import java.io.File
import java.io.FileOutputStream

/**
 * Stands in for the API 34+ framework class, which the unit-test android.jar only stubs:
 * writes go to `.new`, and only finishWrite renames it over the base.
 */
class AtomicFile(private val base: File) {
  private val candidate = File("$base.new")

  fun startWrite(): FileOutputStream {
    base.parentFile?.mkdirs()
    return FileOutputStream(candidate)
  }

  fun finishWrite(stream: FileOutputStream) {
    stream.close()
    candidate.renameTo(base)
  }

  fun failWrite(stream: FileOutputStream) {
    stream.close()
    candidate.delete()
  }
}
