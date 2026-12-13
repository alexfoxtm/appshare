package androidx.activity.result

import androidx.activity.result.contract.ActivityResultContract

interface ActivityResultLauncher<I> {
  fun launch(input: I)
}

interface ActivityResultCaller {
  fun <I, O> registerForActivityResult(
    contract: ActivityResultContract<I, O>,
    callback: (O) -> Unit,
  ): ActivityResultLauncher<I>
}
