package cx.snag.reactnative

import android.content.Context
import cx.snag.ads.SnagAds

/** Built with the Expo plugin option `ads: true` (backend docs/AD_ATTRIBUTION.md §9.3): forwards to cx.snag:snag-ads. */
internal object AdsBridge {
  fun enable(context: Context) = SnagAds.enable(context)
  fun setTrackingAllowed(allowed: Boolean) = SnagAds.setTrackingAllowed(allowed)
  fun isTrackingAllowed(): Boolean = SnagAds.isTrackingAllowed
}
