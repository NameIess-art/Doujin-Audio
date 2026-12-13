package com.doujin.audio.channel

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal class AppLifecycleMethodHandler(
    private val terminateForPendingRestore: () -> Unit,
    private val takePlaybackDetail: () -> String? = { null },
    private val syncWidgetCover: (String, String, Map<*, *>?) -> Unit = { _, _, _ -> },
    private val syncAppTheme: (String, String, Boolean) -> Unit = { _, _, _ -> },
    private val syncWidgetTheme: (String, Map<*, *>) -> Unit = { _, _ -> },
    private val getSystemAccentColor: () -> Int? = { null },
    private val setImmersiveMode: (Boolean) -> Unit = {},
) : MethodChannel.MethodCallHandler {
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val envelope = ChannelEnvelopeResult(result)
        try {
            when (call.method) {
                AppLifecycleMethods.TAKE_PLAYBACK_DETAIL -> envelope.success(takePlaybackDetail())
                AppLifecycleMethods.SYNC_WIDGET_COVER -> {
                    val args = call.argumentReader()
                    require(args.hasKey("colors")) { "Missing colors" }
                    val colors = if (call.argument<Any?>("colors") == null) null else args.requiredMap("colors")
                    syncWidgetCover(args.requiredString("sessionId"), args.requiredString("path"), colors)
                    envelope.success(null)
                }
                AppLifecycleMethods.TERMINATE_FOR_PENDING_RESTORE -> {
                    envelope.success(null)
                    try {
                        terminateForPendingRestore()
                    } catch (_: Exception) {
                        // Response already sent; termination is best-effort.
                    }
                }
                AppLifecycleMethods.SYNC_APP_THEME -> {
                    val preset = call.requiredString("preset")
                    val themeMode = call.requiredString("themeMode")
                    val pureBlackRaw = call.argument<Any?>("pureBlack")
                    val pureBlack = when (pureBlackRaw) {
                        null -> false
                        is Boolean -> pureBlackRaw
                        else -> throw IllegalArgumentException("pureBlack must be a boolean")
                    }
                    val args = call.argumentReader()
                    if (args.hasKey("widgetColors")) {
                        syncWidgetTheme(themeMode, args.requiredMap("widgetColors"))
                    }
                    syncAppTheme(preset, themeMode, pureBlack)
                    envelope.success(null)
                }
                AppLifecycleMethods.GET_SYSTEM_ACCENT_COLOR -> {
                    envelope.success(getSystemAccentColor())
                }
                AppLifecycleMethods.SET_IMMERSIVE_MODE -> {
                    setImmersiveMode(call.argumentReader().requiredBoolean("enabled"))
                    envelope.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (error: IllegalArgumentException) {
            envelope.error(
                ChannelErrorCodes.INVALID_ARGUMENT,
                error.message ?: "Invalid app lifecycle payload",
                mapOf("method" to call.method)
            )
        } catch (error: Exception) {
            envelope.error(
                ChannelErrorCodes.PLATFORM_ERROR,
                error.message ?: "App lifecycle operation failed.",
                mapOf("method" to call.method)
            )
        }
    }
}
