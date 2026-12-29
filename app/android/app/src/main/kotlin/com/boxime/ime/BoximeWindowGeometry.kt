package com.boxime.ime

import org.json.JSONObject
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

enum class NativeHorizontalAlign {
    LEFT, CENTER, RIGHT;

    companion object {
        fun parse(raw: String?): NativeHorizontalAlign = when (raw) {
            "left" -> LEFT
            "right" -> RIGHT
            else -> CENTER
        }
    }
}

data class NativeOrientationGeometry(
    val heightDp: Float,
    val widthFraction: Float,
    val bottomOffsetDp: Float,
    val horizontalAlign: NativeHorizontalAlign,
    val floatingEnabled: Boolean,
    val floatingAutoLandscape: Boolean,
    val floatingWidthDp: Float,
    val floatingHeightDp: Float,
    val floatingXFraction: Float,
    val floatingYFraction: Float,
) {
    fun sanitized(isLandscape: Boolean): NativeOrientationGeometry {
        val minH = if (isLandscape) LANDSCAPE_MIN_HEIGHT_DP else PORTRAIT_MIN_HEIGHT_DP
        val maxH = if (isLandscape) LANDSCAPE_MAX_HEIGHT_DP else PORTRAIT_MAX_HEIGHT_DP
        val defH = if (isLandscape) LANDSCAPE_DEFAULT_HEIGHT_DP else PORTRAIT_DEFAULT_HEIGHT_DP
        val safeFloatW = if (!floatingWidthDp.isFinite() || floatingWidthDp <= 0f) {
            0f
        } else {
            floatingWidthDp.coerceIn(FLOATING_MIN_WIDTH_DP, FLOATING_MAX_WIDTH_DP)
        }
        return copy(
            heightDp = finiteOr(heightDp, defH).coerceIn(minH, maxH),
            widthFraction = finiteOr(widthFraction, 1f).coerceIn(MIN_WIDTH_FRACTION, 1f),
            bottomOffsetDp = finiteOr(bottomOffsetDp, 0f).coerceIn(0f, MAX_BOTTOM_OFFSET_DP),
            floatingWidthDp = safeFloatW,
            floatingHeightDp = finiteOr(
                floatingHeightDp,
                if (isLandscape) 268f else 320f
            ).coerceIn(FLOATING_MIN_HEIGHT_DP, FLOATING_MAX_HEIGHT_DP),
            floatingXFraction = finiteOr(floatingXFraction, 0.5f).coerceIn(0f, 1f),
            floatingYFraction = finiteOr(floatingYFraction, 0.85f).coerceIn(0f, 1f),
        )
    }

    fun isEffectivelyFloating(
        isLandscape: Boolean,
        smallestWidthDp: Float,
        sessionDockOverride: Boolean,
    ): Boolean {
        if (sessionDockOverride) return false
        if (floatingEnabled) return true
        if (isLandscape && floatingAutoLandscape) return true
        return smallestWidthDp >= 600f && floatingAutoLandscape
    }

    companion object {
        const val PORTRAIT_MIN_HEIGHT_DP = 260f
        const val PORTRAIT_MAX_HEIGHT_DP = 460f
        const val PORTRAIT_DEFAULT_HEIGHT_DP = 352f

        const val LANDSCAPE_MIN_HEIGHT_DP = 200f
        const val LANDSCAPE_MAX_HEIGHT_DP = 340f
        const val LANDSCAPE_DEFAULT_HEIGHT_DP = 268f

        const val MIN_WIDTH_FRACTION = 0.68f
        const val MAX_BOTTOM_OFFSET_DP = 96f

        const val FLOATING_MIN_WIDTH_DP = 280f
        const val FLOATING_MAX_WIDTH_DP = 520f
        const val FLOATING_MIN_HEIGHT_DP = 220f
        const val FLOATING_MAX_HEIGHT_DP = 420f
        const val FLOATING_EDGE_MARGIN_DP = 8f
        const val MAX_SCREEN_HEIGHT_RATIO = 0.72f

        fun portraitDefault() = NativeOrientationGeometry(
            heightDp = PORTRAIT_DEFAULT_HEIGHT_DP,
            widthFraction = 1f,
            bottomOffsetDp = 0f,
            horizontalAlign = NativeHorizontalAlign.CENTER,
            floatingEnabled = false,
            floatingAutoLandscape = true,
            floatingWidthDp = 0f,
            floatingHeightDp = 320f,
            floatingXFraction = 0.5f,
            floatingYFraction = 0.84f,
        )

        fun landscapeDefault() = NativeOrientationGeometry(
            heightDp = LANDSCAPE_DEFAULT_HEIGHT_DP,
            widthFraction = 1f,
            bottomOffsetDp = 0f,
            horizontalAlign = NativeHorizontalAlign.CENTER,
            floatingEnabled = true,
            floatingAutoLandscape = true,
            floatingWidthDp = 0f,
            floatingHeightDp = 268f,
            floatingXFraction = 0.5f,
            floatingYFraction = 0.88f,
        )

        fun adaptiveFloatingWidthDp(screenWidthDp: Float, isLandscape: Boolean): Float {
            val ratio = if (isLandscape) 0.54f else 0.84f
            val maxSafe = max(
                min(FLOATING_MIN_WIDTH_DP, screenWidthDp),
                screenWidthDp - FLOATING_EDGE_MARGIN_DP * 2f
            )
            return min((screenWidthDp * ratio).coerceIn(FLOATING_MIN_WIDTH_DP, 460f), maxSafe)
        }

        fun fromSettingsJson(json: String?, isLandscape: Boolean): NativeOrientationGeometry {
            val fallback = if (isLandscape) landscapeDefault() else portraitDefault()
            if (json.isNullOrBlank()) return fallback
            return try {
                val root = JSONObject(json)
                val geometry = root.optJSONObject("geometry") ?: return fallback
                val section = geometry.optJSONObject(if (isLandscape) "landscape" else "portrait")
                    ?: return fallback
                fromJsonObject(section, fallback, isLandscape)
            } catch (_: Exception) {
                fallback
            }
        }

        fun fromMap(map: Map<*, *>?, isLandscape: Boolean): NativeOrientationGeometry {
            val fallback = if (isLandscape) landscapeDefault() else portraitDefault()
            if (map == null) return fallback
            return NativeOrientationGeometry(
                heightDp = (map["height_dp"] as? Number)?.toFloat() ?: fallback.heightDp,
                widthFraction = (map["width_fraction"] as? Number)?.toFloat()
                    ?: fallback.widthFraction,
                bottomOffsetDp = (map["bottom_offset_dp"] as? Number)?.toFloat()
                    ?: fallback.bottomOffsetDp,
                horizontalAlign = NativeHorizontalAlign.parse(map["horizontal_align"] as? String),
                floatingEnabled = (map["floating_enabled"] as? Boolean)
                    ?: fallback.floatingEnabled,
                floatingAutoLandscape = (map["floating_auto_landscape"] as? Boolean)
                    ?: fallback.floatingAutoLandscape,
                floatingWidthDp = (map["floating_width_dp"] as? Number)?.toFloat()
                    ?: fallback.floatingWidthDp,
                floatingHeightDp = (map["floating_height_dp"] as? Number)?.toFloat()
                    ?: fallback.floatingHeightDp,
                floatingXFraction = (map["floating_x_fraction"] as? Number)?.toFloat()
                    ?: fallback.floatingXFraction,
                floatingYFraction = (map["floating_y_fraction"] as? Number)?.toFloat()
                    ?: fallback.floatingYFraction,
            ).sanitized(isLandscape)
        }

        private fun fromJsonObject(
            obj: JSONObject,
            fallback: NativeOrientationGeometry,
            isLandscape: Boolean,
        ): NativeOrientationGeometry {
            return NativeOrientationGeometry(
                heightDp = obj.optDouble("height_dp", fallback.heightDp.toDouble()).toFloat(),
                widthFraction = obj.optDouble("width_fraction", fallback.widthFraction.toDouble())
                    .toFloat(),
                bottomOffsetDp = obj.optDouble(
                    "bottom_offset_dp",
                    fallback.bottomOffsetDp.toDouble()
                ).toFloat(),
                horizontalAlign = NativeHorizontalAlign.parse(
                    obj.optString("horizontal_align", fallback.horizontalAlign.name.lowercase())
                ),
                floatingEnabled = obj.optBoolean("floating_enabled", fallback.floatingEnabled),
                floatingAutoLandscape = obj.optBoolean(
                    "floating_auto_landscape",
                    fallback.floatingAutoLandscape
                ),
                floatingWidthDp = obj.optDouble(
                    "floating_width_dp",
                    fallback.floatingWidthDp.toDouble()
                ).toFloat(),
                floatingHeightDp = obj.optDouble(
                    "floating_height_dp",
                    fallback.floatingHeightDp.toDouble()
                ).toFloat(),
                floatingXFraction = obj.optDouble(
                    "floating_x_fraction",
                    fallback.floatingXFraction.toDouble()
                ).toFloat(),
                floatingYFraction = obj.optDouble(
                    "floating_y_fraction",
                    fallback.floatingYFraction.toDouble()
                ).toFloat(),
            ).sanitized(isLandscape)
        }

        private fun finiteOr(value: Float, fallback: Float): Float =
            if (value.isFinite()) value else fallback
    }
}

data class ResolvedNativeWindowBox(
    val floating: Boolean,
    val leftPx: Int,
    val topPx: Int,
    val widthPx: Int,
    val heightPx: Int,
    val bottomOffsetPx: Int,
    val minLeftPx: Int,
    val maxLeftPx: Int,
    val minTopPx: Int,
    val maxTopPx: Int,
)

object BoximeWindowGeometry {
    fun resolve(
        geometry: NativeOrientationGeometry,
        screenWidthPx: Int,
        screenHeightPx: Int,
        density: Float,
        isLandscape: Boolean,
        smallestWidthDp: Float,
        topInsetPx: Int,
        bottomInsetPx: Int,
        sessionDockOverride: Boolean,
    ): ResolvedNativeWindowBox {
        val safeDensity = max(density, 0.5f)
        val screenW = max(screenWidthPx, 1)
        val screenH = max(screenHeightPx, 1)
        val screenWDp = screenW / safeDensity
        val screenHDp = screenH / safeDensity
        val topSafePx = topInsetPx.coerceIn(0, (screenH * 0.35f).roundToInt())
        val bottomSafePx = bottomInsetPx.coerceIn(0, (screenH * 0.35f).roundToInt())
        val maxBoardHPx = min(
            screenH,
            max((180f * safeDensity).roundToInt(), (screenH * NativeOrientationGeometry.MAX_SCREEN_HEIGHT_RATIO).roundToInt())
        )
        val g = geometry.sanitized(isLandscape)
        val isFloating = g.isEffectivelyFloating(isLandscape, smallestWidthDp, sessionDockOverride)

        if (isFloating) {
            val marginPx = (NativeOrientationGeometry.FLOATING_EDGE_MARGIN_DP * safeDensity).roundToInt()
            val availWPx = max(1, screenW - marginPx * 2)
            val availHPx = max(1, screenH - topSafePx - bottomSafePx - marginPx * 2)
            val rawWDp = if (g.floatingWidthDp > 0f) {
                g.floatingWidthDp
            } else {
                NativeOrientationGeometry.adaptiveFloatingWidthDp(screenWDp, isLandscape)
            }
            val widthPx = min((rawWDp * safeDensity).roundToInt(), availWPx)
            val heightPx = min(
                min((g.floatingHeightDp * safeDensity).roundToInt(), maxBoardHPx),
                availHPx
            )
            val minLeftPx = marginPx
            val maxLeftPx = max(minLeftPx, screenW - marginPx - widthPx)
            val minTopPx = topSafePx + marginPx
            val maxTopPx = max(minTopPx, screenH - bottomSafePx - marginPx - heightPx)
            val leftPx = minLeftPx + ((maxLeftPx - minLeftPx) * g.floatingXFraction).roundToInt()
            val topPx = minTopPx + ((maxTopPx - minTopPx) * g.floatingYFraction).roundToInt()
            return ResolvedNativeWindowBox(
                floating = true,
                leftPx = leftPx.coerceIn(minLeftPx, maxLeftPx),
                topPx = topPx.coerceIn(minTopPx, maxTopPx),
                widthPx = widthPx,
                heightPx = heightPx,
                bottomOffsetPx = 0,
                minLeftPx = minLeftPx,
                maxLeftPx = maxLeftPx,
                minTopPx = minTopPx,
                maxTopPx = maxTopPx,
            )
        } else {
            val heightPx = min((g.heightDp * safeDensity).roundToInt(), maxBoardHPx)
            val maxOffsetPx = max(0, screenH - topSafePx - heightPx)
            val bottomOffsetPx = min((g.bottomOffsetDp * safeDensity).roundToInt(), maxOffsetPx)
            val topPx = max(topSafePx, screenH - heightPx - bottomOffsetPx)
            return ResolvedNativeWindowBox(
                floating = false,
                leftPx = 0,
                topPx = topPx,
                widthPx = screenW,
                heightPx = heightPx,
                bottomOffsetPx = bottomOffsetPx,
                minLeftPx = 0,
                maxLeftPx = 0,
                minTopPx = topSafePx,
                maxTopPx = max(topSafePx, screenH - heightPx),
            )
        }
    }

    fun editStageHeightPx(screenHeightPx: Int, density: Float, isLandscape: Boolean): Int {
        val maxH = if (isLandscape) {
            NativeOrientationGeometry.LANDSCAPE_MAX_HEIGHT_DP
        } else {
            NativeOrientationGeometry.PORTRAIT_MAX_HEIGHT_DP
        }
        val desired = ((maxH + NativeOrientationGeometry.MAX_BOTTOM_OFFSET_DP + 24f) * max(density, 0.5f)).roundToInt()
        val cap = (screenHeightPx * 0.80f).roundToInt()
        return min(desired, max(cap, (280f * max(density, 0.5f)).roundToInt()))
    }

    fun computeFractions(
        leftPx: Int,
        topPx: Int,
        box: ResolvedNativeWindowBox,
    ): Pair<Float, Float> {
        val travelX = max(0, box.maxLeftPx - box.minLeftPx)
        val travelY = max(0, box.maxTopPx - box.minTopPx)
        val fx = if (travelX > 0) {
            ((leftPx - box.minLeftPx).toFloat() / travelX.toFloat()).coerceIn(0f, 1f)
        } else {
            0.5f
        }
        val fy = if (travelY > 0) {
            ((topPx - box.minTopPx).toFloat() / travelY.toFloat()).coerceIn(0f, 1f)
        } else {
            0.5f
        }
        return fx to fy
    }
}
