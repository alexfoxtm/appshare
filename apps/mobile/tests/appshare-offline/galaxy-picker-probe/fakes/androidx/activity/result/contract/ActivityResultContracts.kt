package androidx.activity.result.contract

import android.net.Uri

abstract class ActivityResultContract<I, O>

/** Only the two single-document contracts the picker registers. */
class ActivityResultContracts {
  class OpenDocument : ActivityResultContract<Array<String>, Uri?>()

  class CreateDocument(val mimeType: String) : ActivityResultContract<String, Uri?>()
}
