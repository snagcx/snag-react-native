package cx.snag.reactnative

import android.content.Context
import expo.modules.kotlin.exception.CodedException

/** Built without the Expo plugin option `ads: true`: snag-ads isn't in the app, so every call says how to add it. */
internal object AdsBridge {
  private fun missing() = CodedException(
    "ads_not_enabled",
    "SnagAds isn't in this build. Add the option to the config plugin: [\"@snag/react-native\", { \"ads\": true }], " +
      "then rebuild the app (npx expo prebuild).",
    null,
  )

  fun enable(@Suppress("UNUSED_PARAMETER") context: Context): Unit = throw missing()
  fun setTrackingAllowed(@Suppress("UNUSED_PARAMETER") allowed: Boolean): Unit = throw missing()
  fun isTrackingAllowed(): Boolean = throw missing()
}
