package sill.android

import android.app.Activity
import android.view.View
import androidx.window.layout.FoldingFeature
import androidx.window.layout.WindowInfoTracker
import androidx.window.layout.WindowLayoutInfo
import androidx.window.java.layout.WindowInfoTrackerCallbackAdapter
import sill.protocol.HingeBand
import androidx.core.util.Consumer

/**
 * The window's folding feature, as a hinge in a view's coordinates. Flat and the cover report no
 * half-open hinge, which [sill.protocol.FoldPosture] lays out as the whole window.
 */
class FoldWatch(
    private val activity: Activity,
    private val onFeature: (FoldingFeature?) -> Unit,
) {
    private val adapter = WindowInfoTrackerCallbackAdapter(WindowInfoTracker.getOrCreate(activity))
    private val consumer = Consumer<WindowLayoutInfo> { info ->
        val feature = info.displayFeatures.filterIsInstance<FoldingFeature>().firstOrNull()
        onFeature(feature)
    }

    fun start() {
        adapter.addWindowLayoutInfoListener(activity, activity.mainExecutor, consumer)
    }

    fun stop() {
        adapter.removeWindowLayoutInfoListener(consumer)
    }

    companion object {
        /**
         * [feature]'s bounds, moved into [view].
         * Includes the physical occlusion so a direct-touch viewer can span a continuous crease.
         */
        fun hingeIn(view: View, feature: FoldingFeature?): HingeBand? {
            if (feature == null) return null
            val loc = IntArray(2)
            view.getLocationInWindow(loc)
            val b = feature.bounds
            return HingeBand(
                left = b.left - loc[0],
                top = b.top - loc[1],
                right = b.right - loc[0],
                bottom = b.bottom - loc[1],
                vertical = feature.orientation == FoldingFeature.Orientation.VERTICAL,
                halfOpen = feature.state == FoldingFeature.State.HALF_OPENED,
                occludes = feature.occlusionType == FoldingFeature.OcclusionType.FULL,
                separating = feature.isSeparating,
            )
        }
    }
}
