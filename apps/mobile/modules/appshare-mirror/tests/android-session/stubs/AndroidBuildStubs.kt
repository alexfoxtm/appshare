package android.os

/** The two Build facts MirrorHomeBinding's Context overload reads. */
object Build {
  object VERSION {
    @JvmField
    var SDK_INT: Int = 34
  }

  @JvmField
  var MODEL: String = "Fixture"
}
