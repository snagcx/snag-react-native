package cx.snag.reactnative

import android.content.Context
import android.content.Intent
import androidx.compose.ui.graphics.Color
import cx.snag.AdRevenuePrecision
import cx.snag.Snag
import cx.snag.SnagAttributionProvider
import cx.snag.SnagCancelFlowResult
import cx.snag.SnagError
import cx.snag.SnagLogLevel
import cx.snag.SnagNotification
import cx.snag.SnagOfferPurchase
import cx.snag.SnagOptions
import cx.snag.SnagPaywallOutcome
import cx.snag.SnagTheme
import cx.snag.SnagTraits
import cx.snag.SnagUser
import cx.snag.SnagReferralClaimResult
import cx.snag.SnagReferralInfo
import cx.snag.SnagReferralReward
import cx.snag.SnagReferralRewardSummary
import cx.snag.SnagReferralSource
import expo.modules.kotlin.exception.CodedException
import expo.modules.kotlin.functions.Coroutine
import expo.modules.kotlin.functions.Queues
import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition
import expo.modules.kotlin.records.Field
import expo.modules.kotlin.records.Record
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.longOrNull
import org.json.JSONArray
import org.json.JSONObject
import java.io.Closeable
import java.time.Instant
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/** Bridges the JS `Snag` API to the native Android SDK (cx.snag). */
class SnagModule : Module() {
  private val context: Context
    get() = appContext.reactContext?.applicationContext ?: throw CodedException("no_context", "React context is gone", null)

  /** Purchases the native SDK asked JS to make, waiting for `resolvePurchase`. */
  private val pendingPurchases = ConcurrentHashMap<String, CompletableDeferred<Boolean>>()

  /** Custom referral rewards the native SDK asked JS to grant, waiting for `resolveCustomReward`. */
  private val pendingRewards = ConcurrentHashMap<String, CompletableDeferred<Boolean>>()

  /** The native flags listener, registered while JS listens to `onFlagsChanged`. */
  private var flagsListener: Closeable? = null

  /** A Snag notification tap that launched the app before JS called configure. */
  private var pendingIntent: Intent? = null

  /** The launch intent already routed, so a second configure doesn't open it again. */
  private var routedLaunchIntent: Intent? = null

  override fun definition() = ModuleDefinition {
    Name("Snag")

    Events("onUserChange", "onUnreadCountChange", "onNotificationOpened", "onDeepLink", "onPaywallRequested",
      "onPurchaseRequested", "onCustomRewardRequested", "onFlagsChanged")

    OnNewIntent { intent -> routeNotificationIntent(intent) }

    OnDestroy {
      Snag.onUserChange = null
      Snag.onUnreadCountChange = null
      setHandlers(deepLink = false, paywall = false, notificationOpened = false, purchase = false, customReward = false)
      pendingRewards.values.forEach { it.complete(false) }
      pendingRewards.clear()
      pendingPurchases.values.forEach { it.complete(false) }
      pendingPurchases.clear()
      flagsListener?.close()
      flagsListener = null
    }

    // One native listener while JS has any `onFlagsChanged` listener (the native SDK keeps it across configure).
    OnStartObserving("onFlagsChanged") {
      flagsListener?.close()
      flagsListener = Snag.addFlagsListener { flags -> sendEvent("onFlagsChanged", mapOf("flags" to flagsToJs(flags))) }
    }

    OnStopObserving("onFlagsChanged") {
      flagsListener?.close()
      flagsListener = null
    }

    // --- setup ------------------------------------------------------------------------------------------------

    AsyncFunction("configure") { appKey: String, options: OptionsRecord ->
      val opts = SnagOptions(
        apiUrl = options.apiUrl,
        flushIntervalSeconds = options.flushIntervalSeconds.toLong().coerceAtLeast(1),
        flushAt = options.flushAt,
        maxQueuedEvents = options.maxQueuedEvents,
        logLevel = logLevel(options.logLevel),
        observePurchases = options.observePurchases,
        autoCapture = options.autoCapture,
        analyticsEnabled = options.analyticsEnabled,
      )
      // Passing the activity lets in-app messages show over the screen that's already open.
      val activity = appContext.currentActivity
      Snag.configure(activity ?: context, appKey, opts)
      Snag.onUserChange = { user -> sendEvent("onUserChange", user.toJs()) }
      Snag.onUnreadCountChange = { n -> sendEvent("onUnreadCountChange", mapOf("count" to n)) }

      pendingIntent?.let { pendingIntent = null; Snag.handleNotificationIntent(it) }
      activity?.intent?.let { intent ->
        if (intent !== routedLaunchIntent) {
          routedLaunchIntent = intent
          routeNotificationIntent(intent)
        }
      }
    }.runOnQueue(Queues.MAIN)

    Function("isConfigured") { Snag.isConfigured }

    Function("nativeSdkVersion") { Snag.SDK_VERSION }

    // --- identity ---------------------------------------------------------------------------------------------

    AsyncFunction("identify") Coroutine { userId: String, userHash: String?, traits: TraitsRecord? ->
      await<SnagUser> { Snag.identify(userId, userHash, traits?.toNative(), it) }.toJs()
    }

    AsyncFunction("setTraits") Coroutine { traits: TraitsRecord ->
      await<SnagUser> { Snag.setTraits(traits.toNative(), it) }.toJs()
    }

    // SnagAds (backend docs/AD_ATTRIBUTION.md §9.3); without the plugin option `ads: true` these reject.
    Function("trackingAuthorizationDidChange") { } // iOS only (App Tracking Transparency)
    Function("setAnalyticsEnabled") { enabled: Boolean -> Snag.setAnalyticsEnabled(enabled) }
    Function("isAnalyticsEnabled") { -> Snag.isAnalyticsEnabled }
    AsyncFunction("adsEnable") { AdsBridge.enable(context) }
    AsyncFunction("adsSetTrackingAllowed") { allowed: Boolean -> AdsBridge.setTrackingAllowed(allowed) }
    AsyncFunction("adsIsTrackingAllowed") { AdsBridge.isTrackingAllowed() }

    AsyncFunction("logout") Coroutine { -> await<Unit> { Snag.logout(it) } }

    AsyncFunction("deleteUser") Coroutine { -> await<Unit> { Snag.deleteUser(it) } }

    Function("currentUser") { Snag.currentUser?.toJs() }

    Function("appAccountToken") { Snag.appAccountToken }

    // --- events -----------------------------------------------------------------------------------------------

    Function("track") { name: String, properties: Map<String, Any?> ->
      Snag.track(name, properties.mapValues { normalize(it.value) })
    }

    AsyncFunction("flush") Coroutine { -> await<Boolean> { Snag.flush(it) }; Unit }

    // --- product analytics ------------------------------------------------------------------------------------

    Function("screen") { name: String, properties: Map<String, Any?> ->
      Snag.screen(name, properties.mapValues { normalize(it.value) })
    }

    Function("onboardingStep") { step: String, index: Int -> Snag.onboardingStep(step, index) }

    Function("onboardingCompleted") { Snag.onboardingCompleted() }

    Function("paywallViewed") { paywall: String, placement: String? -> Snag.paywallViewed(paywall, placement) }

    Function("paywallClosed") { paywall: String, outcome: String, productId: String?, placement: String? ->
      val o = SnagPaywallOutcome.entries.firstOrNull { it.value == outcome }
        ?: throw CodedException("invalid_outcome", "Unknown paywall outcome '$outcome': use purchased, dismissed or restored", null)
      Snag.paywallClosed(paywall, o, productId, placement)
    }

    Function("purchaseRestored") { productId: String? -> Snag.purchaseRestored(productId) }

    // --- games ------------------------------------------------------------------------------------------------

    Function("levelStarted") { level: Int -> Snag.levelStarted(level) }
    Function("levelCompleted") { level: Int, score: Int? -> Snag.levelCompleted(level, score) }
    Function("levelFailed") { level: Int, reason: String? -> Snag.levelFailed(level, reason) }
    Function("levelQuit") { level: Int -> Snag.levelQuit(level) }
    Function("levelPaused") { Snag.levelPaused() }
    Function("levelResumed") { Snag.levelResumed() }
    Function("tutorialCompleted") { seconds: Double? -> Snag.tutorialCompleted(seconds) }

    // --- ad revenue -------------------------------------------------------------------------------------------

    // The JS side already checked `value` (a plain decimal string > 0) and `currency`; the native SDK queues the
    // reserved `snag_ad_revenue` event.
    Function("trackAdRevenue") { value: String, currency: String, precision: String, network: String, format: String,
                                 adUnitId: String?, placement: String? ->
      val amount = value.toBigDecimalOrNull()
      if (amount == null) {
        android.util.Log.w("Snag", "Snag.trackAdRevenue: couldn't read value '$value'; ignored")
      } else {
        val p = AdRevenuePrecision.entries.firstOrNull { it.wireValue == precision } ?: AdRevenuePrecision.UNKNOWN
        Snag.trackAdRevenue(amount, currency, p, network, format, adUnitId, placement)
      }
    }

    // --- feature flags and remote config ----------------------------------------------------------------------

    // Synchronous reads from the native cache; the native SDK records `snag_flag_exposed`. JS picks the typed
    // `config` call from its default's type; JS numbers are doubles, and an integral Double reaches JS as an integer.

    Function("flag") { key: String, defaultValue: Boolean -> Snag.flag(key, defaultValue) }

    Function("configString") { key: String, defaultValue: String -> Snag.config(key, defaultValue) }

    Function("configNumber") { key: String, defaultValue: Double -> Snag.config(key, defaultValue) }

    Function("configBool") { key: String, defaultValue: Boolean -> Snag.config(key, defaultValue) }

    // A `json` value (object or array) as plain maps and lists, or null.
    Function("configJson") { key: String -> jsonToJs(Snag.configJson(key)) }

    Function("flagVariant") { key: String -> Snag.flagVariant(key) }

    Function("flags") { flagsToJs(Snag.flags()) }

    AsyncFunction("refreshFlags") Coroutine { ->
      flagsToJs(await<Map<String, Any?>> { Snag.refreshFlags(it) })
    }

    // --- attribution ------------------------------------------------------------------------------------------

    // The JS side already checked the provider and made `data` JSON-safe; the native SDK dedupes, persists and
    // retries.
    Function("setAttribution") { data: Map<String, Any?>, provider: String ->
      val p = SnagAttributionProvider.fromWireValue(provider)
      if (p == null) {
        android.util.Log.w("Snag", "Snag.setAttribution: unknown provider '$provider'; ignored")
      } else {
        Snag.setAttribution(data.mapValues { normalize(it.value) }, p)
      }
    }

    // --- push -------------------------------------------------------------------------------------------------

    Function("setPushToken") { token: String -> Snag.setPushToken(token) }

    AsyncFunction("handleNotification") { data: Map<String, Any?> ->
      Snag.handleNotification(data.stringValues())
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("handleRemoteMessage") { data: Map<String, Any?>, title: String?, body: String?, imageUrl: String? ->
      Snag.handleRemoteMessage(context, data.stringValues(), title, body, imageUrl)
    }

    Function("setOpensMessengerForReplies") { value: Boolean -> Snag.opensMessengerForReplies = value }

    // --- messenger --------------------------------------------------------------------------------------------

    Function("unreadCount") { Snag.unreadCount }

    Function("setTheme") { theme: ThemeRecord ->
      Snag.theme = SnagTheme(
        primary = theme.primary?.let { Color(it.toLong().toInt()) },
        onPrimary = Color(theme.onPrimary.toLong().toInt()),
        cornerRadiusDp = theme.cornerRadius.toInt(),
        colorScheme = theme.colorScheme,
      )
    }

    AsyncFunction("presentMessenger") { conversationId: String?, startNewConversation: Boolean ->
      Snag.presentMessenger(appContext.currentActivity, conversationId, startNewConversation)
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("presentHelpCenter") { ->
      Snag.presentHelpCenter(appContext.currentActivity)
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("presentArticle") { id: String ->
      Snag.presentArticle(id, appContext.currentActivity)
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("presentFeedback") { ->
      Snag.presentFeedback(appContext.currentActivity)
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("presentCancelFlow") Coroutine { ->
      withContext(Dispatchers.Main) {
        suspendCancellableCoroutine { cont ->
          Snag.presentCancelFlow(appContext.currentActivity) { r ->
            cont.resume(
              when (r) {
                SnagCancelFlowResult.SAVED -> "saved"
                SnagCancelFlowResult.PAUSED -> "paused"
                SnagCancelFlowResult.CHATTING -> "chatting"
                SnagCancelFlowResult.PROCEEDED_TO_CANCEL -> "proceededToCancel"
                SnagCancelFlowResult.DISMISSED -> "dismissed"
              }
            )
          }
        }
      }
    }

    // --- in-app messages --------------------------------------------------------------------------------------

    AsyncFunction("setInAppMessagesPaused") { paused: Boolean -> Snag.inAppMessagesPaused = paused }

    AsyncFunction("checkForInAppMessages") { -> Snag.checkForInAppMessages() }

    Function("setHandlers") { deepLink: Boolean, paywall: Boolean, notificationOpened: Boolean, purchase: Boolean,
                              customReward: Boolean ->
      setHandlers(deepLink, paywall, notificationOpened, purchase, customReward)
    }

    Function("resolvePurchase") { requestId: String, purchased: Boolean, errorMessage: String? ->
      val waiting = pendingPurchases.remove(requestId) ?: return@Function
      if (errorMessage != null) waiting.completeExceptionally(CodedException("purchase_failed", errorMessage, null))
      else waiting.complete(purchased)
    }

    // --- retention --------------------------------------------------------------------------------------------

    AsyncFunction("redeemOffer") Coroutine { idOrKey: String ->
      val activity = appContext.currentActivity ?: throw CodedException("no_activity", "No activity to show Google Play", null)
      await<Boolean> { Snag.redeemOffer(activity, idOrKey, completion = it) }
    }

    AsyncFunction("syncPurchases") Coroutine { -> await<Unit> { Snag.syncPurchases(it) } }

    AsyncFunction("reportPurchase") Coroutine { productId: String, purchaseToken: String?, orderId: String? ->
      await<Unit> { Snag.reportPurchase(purchaseToken ?: "", productId, orderId, it) }
    }

    // --- referrals --------------------------------------------------------------------------------------------

    AsyncFunction("referralInfo") Coroutine { -> coded { Snag.referrals.info() }.toJs() }

    AsyncFunction("claimReferral") Coroutine { code: String, source: String ->
      val s = SnagReferralSource.entries.firstOrNull { it.wireValue == source }
        ?: throw CodedException("invalid_source", "Unknown claim source '$source': use manual, link or install_referrer", null)
      coded { Snag.referrals.claim(code, s) }.toJs()
    }

    Function("handleReferralUrl") { url: String -> Snag.referrals.handle(url) }

    AsyncFunction("shareReferral") { ->
      val activity = appContext.currentActivity ?: throw CodedException("no_activity", "No activity to share from", null)
      Snag.referrals.share(activity)
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("presentReferralSheet") { ->
      Snag.referrals.presentSheet(appContext.currentActivity)
    }.runOnQueue(Queues.MAIN)

    AsyncFunction("redeemReferralReward") Coroutine { reward: Map<String, Any?> ->
      coded { Snag.referrals.redeem(referralRewardFromJs(reward), appContext.currentActivity) }
    }

    Function("resolveCustomReward") { requestId: String, granted: Boolean ->
      pendingRewards.remove(requestId)?.complete(granted)
    }

    Function("markReferralRewardShown") { reward: Map<String, Any?> ->
      Snag.referrals.markShown(referralRewardFromJs(reward))
    }
  }

  private fun routeNotificationIntent(intent: Intent?) {
    if (intent?.getStringExtra("snag") == null) return
    if (!Snag.isConfigured) { pendingIntent = intent; return }
    Snag.handleNotificationIntent(intent)
  }

  private fun setHandlers(
    deepLink: Boolean, paywall: Boolean, notificationOpened: Boolean, purchase: Boolean, customReward: Boolean,
  ) {
    Snag.onDeepLink = if (deepLink) { url -> sendEvent("onDeepLink", mapOf("url" to url)); true } else null
    Snag.onPaywallRequested =
      if (paywall) { placement -> sendEvent("onPaywallRequested", mapOf("placement" to placement)) } else null
    Snag.onNotificationOpened =
      if (notificationOpened) { n -> sendEvent("onNotificationOpened", n.toJs()) } else null
    Snag.purchaseHandler = if (purchase) { p -> askJsToPurchase(p) } else null
    // The native SDK reserves the reward on Snag's servers, then waits here for the JS handler's answer.
    Snag.referrals.onCustomReward = null
    Snag.referrals.onCustomRewardAsync = if (customReward) { r -> askJsToGrant(r) } else null
  }

  private suspend fun askJsToGrant(r: SnagReferralReward): Boolean {
    val id = UUID.randomUUID().toString()
    val waiting = CompletableDeferred<Boolean>()
    pendingRewards[id] = waiting
    try {
      sendEvent("onCustomRewardRequested", mapOf("requestId" to id, "reward" to r.toJs()))
      return waiting.await()
    } finally {
      pendingRewards.remove(id)
    }
  }

  private suspend fun askJsToPurchase(p: SnagOfferPurchase): Boolean {
    val id = UUID.randomUUID().toString()
    val waiting = CompletableDeferred<Boolean>()
    pendingPurchases[id] = waiting
    try {
      sendEvent("onPurchaseRequested", mapOf("requestId" to id, "purchase" to p.toJs()))
      return waiting.await()
    } finally {
      pendingPurchases.remove(id)
    }
  }
}

// --- records (JS → native) ---------------------------------------------------------------------------------------

class OptionsRecord : Record {
  @Field val apiUrl: String = "https://api.snag.cx"
  @Field val flushIntervalSeconds: Double = 15.0
  @Field val flushAt: Int = 20
  @Field val maxQueuedEvents: Int = 1000
  @Field val logLevel: String = "warning"
  @Field val observePurchases: Boolean = true
  @Field val apnsSandbox: Boolean? = null
  @Field val autoCapture: Boolean = true
  /** iOS only (SKAdNetwork); accepted here so both platforms take the same options. */
  @Field val conversionValues: Boolean = true
  @Field val analyticsEnabled: Boolean = true
}

class TraitsRecord : Record {
  @Field val email: String? = null
  @Field val name: String? = null
  @Field val phone: String? = null
  @Field val avatarUrl: String? = null
  @Field val attributes: Map<String, Any?>? = null

  fun toNative() = SnagTraits(email, name, phone, avatarUrl, attributes?.mapValues { normalize(it.value) })
}

class ThemeRecord : Record {
  @Field val primary: Double? = null
  @Field val onPrimary: Double = 0xFFFFFFFF.toDouble()
  @Field val cornerRadius: Double = 18.0
  @Field val colorScheme: String? = null
}

private fun logLevel(name: String) = when (name) {
  "debug" -> SnagLogLevel.DEBUG
  "info" -> SnagLogLevel.INFO
  "error" -> SnagLogLevel.ERROR
  "none" -> SnagLogLevel.NONE
  else -> SnagLogLevel.WARNING
}

// --- errors ------------------------------------------------------------------------------------------------------

/** Runs a suspending native call; native errors become [CodedException]s with a stable code. */
private suspend fun <T> coded(call: suspend () -> T): T = try {
  call()
} catch (e: CancellationException) {
  throw e
} catch (e: Throwable) {
  throw e.toCodedException()
}

/** Awaits a native completion callback; native errors become [CodedException]s with a stable code. */
private suspend fun <T> await(call: ((Result<T>) -> Unit) -> Unit): T = suspendCancellableCoroutine { cont ->
  call { r -> r.fold({ cont.resume(it) }, { cont.resumeWithException(it.toCodedException()) }) }
}

private fun Throwable.toCodedException(): CodedException = when (this) {
  is CodedException -> this
  is SnagError.NotConfigured -> CodedException("not_configured", message, this)
  is SnagError.Api -> CodedException(code, message, this)
  is SnagError.Network -> CodedException("network", message, this)
  is SnagError.InvalidEventName -> CodedException("invalid_event_name", message, this)
  is SnagError.Decoding -> CodedException("decoding", message, this)
  else -> CodedException("snag_error", message ?: toString(), this)
}

// --- conversions (native → JS) -----------------------------------------------------------------------------------

private fun SnagUser.toJs(): Map<String, Any?> = mapOf(
  "id" to id, "userId" to userId, "anonymous" to anonymous, "email" to email, "name" to name,
  "avatarUrl" to avatarUrl, "attributes" to attributes.mapValues { it.value.toPlain() },
  "appAccountToken" to appAccountToken,
)

private fun SnagNotification.toJs(): Map<String, Any?> = mapOf(
  "kind" to kind.name.lowercase(), "deliveryId" to deliveryId, "conversationId" to conversationId,
  "messageId" to messageId, "link" to link, "sourceId" to sourceId,
)

private fun SnagOfferPurchase.toJs(): Map<String, Any?> = mapOf(
  "offer" to with(offer) {
    mapOf(
      "id" to id, "key" to key, "title" to title, "body" to body, "cta" to cta, "price" to price, "was" to was,
      "productId" to productId, "iosOfferId" to iosOfferId, "androidOfferId" to androidOfferId,
      "androidBasePlanId" to androidBasePlanId, "offerType" to offerType,
    )
  },
  "accountToken" to obfuscatedAccountId,
  "signature" to null,
)

private fun SnagReferralRewardSummary.toJs(): Map<String, Any?> = mapOf("kind" to kind, "label" to label)

private fun SnagReferralReward.toJs(): Map<String, Any?> = mapOf(
  "id" to id, "role" to role, "kind" to kind, "label" to label, "status" to status, "code" to code,
  "redeemUrl" to redeemUrl, "offerId" to offerId, "value" to value, "createdAt" to createdAt.toString(),
  "isRedeemable" to isRedeemable,
)

private fun SnagReferralInfo.toJs(): Map<String, Any?> = mapOf(
  "enabled" to enabled, "code" to code, "url" to url, "shareText" to shareText,
  "inviteeReward" to inviteeReward.toJs(), "referrerReward" to referrerReward.toJs(), "invited" to invited,
  "qualified" to qualified, "referredBy" to referredBy, "rewards" to rewards.map { it.toJs() },
)

private fun SnagReferralClaimResult.toJs(): Map<String, Any?> =
  mapOf("status" to status, "rejectReason" to rejectReason, "reward" to reward?.toJs())

/** Rebuilds a reward from the JS model (as [toJs] made it). */
private fun referralRewardFromJs(m: Map<String, Any?>): SnagReferralReward {
  fun text(key: String) = (m[key] as? String)?.takeIf { it.isNotEmpty() }
  val id = text("id") ?: throw CodedException("invalid_reward", "Pass a reward from Snag.referrals.info() or claim()", null)
  return SnagReferralReward(
    id = id, role = text("role") ?: "", kind = text("kind") ?: "", label = text("label") ?: "",
    status = text("status") ?: "", code = text("code"), redeemUrl = text("redeemUrl"), offerId = text("offerId"),
    value = text("value"),
    createdAt = text("createdAt")?.let { runCatching { Instant.parse(it) }.getOrNull() } ?: Instant.EPOCH,
  )
}

private fun JsonElement.toPlain(): Any? = when (this) {
  is JsonNull -> null
  is JsonObject -> mapValues { it.value.toPlain() }
  is JsonArray -> map { it.toPlain() }
  is JsonPrimitive -> if (isString) content else booleanOrNull ?: longOrNull ?: doubleOrNull ?: content
}

/** JS numbers arrive as doubles: whole ones become longs so `10` isn't sent as `10.0`. */
private fun normalize(v: Any?): Any? = when (v) {
  is Double -> if (v % 1.0 == 0.0 && kotlin.math.abs(v) < 9.007199254740992E15) v.toLong() else v
  is Float -> normalize(v.toDouble())
  is Map<*, *> -> v.entries.associate { (k, value) -> k.toString() to normalize(value) }
  is List<*> -> v.map { normalize(it) }
  else -> v
}

private fun flagsToJs(flags: Map<String, Any?>): Map<String, Any?> = flags.mapValues { jsonToJs(it.value) }

/** org.json objects and arrays (as the native flag API returns them) → maps and lists the bridge can pass. */
private fun jsonToJs(v: Any?): Any? = when (v) {
  null, JSONObject.NULL -> null
  is JSONObject -> v.keys().asSequence().associateWith { jsonToJs(v.opt(it)) }
  is JSONArray -> (0 until v.length()).map { jsonToJs(v.opt(it)) }
  else -> v
}

/** FCM data is all strings; a `snag` payload that arrives as an object goes back to JSON. */
private fun Map<String, Any?>.stringValues(): Map<String, String> = entries.mapNotNull { (k, v) ->
  when (v) {
    null -> null
    is String -> k to v
    is Map<*, *> -> k to JSONObject(v).toString()
    else -> k to v.toString()
  }
}.toMap()
