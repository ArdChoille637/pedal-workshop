// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
//
// Part identity for stock matching. Port of WorkshopCore/Models/PartValue.swift.

package com.pedalworkshop.domain

import com.pedalworkshop.data.Component
import java.math.BigDecimal

/**
 * Two spellings of the same part ("4k7" and "4.7 kΩ", "100n" and "0.1µF")
 * give equal keys. [isNumeric] is true when the value was read as an
 * electrical quantity, not as text.
 */
data class PartKey(val category: String, val value: String, val isNumeric: Boolean)

fun partKey(category: String, value: String): PartKey {
    val cat = category.trim().lowercase()
    val text = value.trim().lowercase()
    val parsed = PartValue.parse(text.filterNot { it.isWhitespace() }, cat)
    return PartKey(cat, parsed ?: text, parsed != null)
}

val Component.partKey: PartKey get() = partKey(category, displayValue)

/**
 * The value, with its unit when the value alone is a bare number ("10" + "uF").
 * A value with its own unit ignores valueUnit: the sample data pairs "100nF"
 * with "farad".
 */
val Component.displayValue: String
    get() {
        val number = value.trim()
        val unit = valueUnit.orEmpty().trim()
        val addsUnit = unit.isNotEmpty() &&
            unit.lowercase() !in setOf("ohm", "ohms", "r", "ω") &&
            number.all { it in '0'..'9' || it == '.' } &&
            partKey(category, number + unit).isNumeric
        return if (addsUnit) number + unit else value
    }

/**
 * Reads resistor, potentiometer, capacitor and inductor values as exact numbers.
 * Other categories are never parsed: "1N4148" and "2N3904" are names, not nanofarads.
 */
private object PartValue {
    /** A key such as "ohm4700", or null when the text is not fully understood. */
    fun parse(s: String, category: String): String? = when (category) {
        // A value in nanofarads filed under resistors still has one meaning.
        "resistor" -> ohms(s) ?: farads(s)
        "potentiometer" -> pot(s)
        "capacitor" -> farads(s)
        "inductor" -> henries(s)
        else -> null
    }

    // Longest first, so "antilog" is not read as "log".
    private val tapers = listOf(
        "reverseaudio" to "c", "logarithmic" to "a", "reverselog" to "c", "antilog" to "c",
        "reverse" to "c", "linear" to "b", "audio" to "a", "log" to "a", "lin" to "b", "rev" to "c",
        "a" to "a", "b" to "b", "c" to "c", "w" to "w",
    )

    /**
     * Taper plus resistance, using the modern code (A = audio, B = linear).
     * Without a taper the key is the bare resistance, which matches no taper.
     */
    private fun pot(text: String): String? {
        val s = text.removeSuffix("taper")
        for ((word, code) in tapers) {
            if (s.endsWith(word)) ohms(s.removeSuffix(word))?.let { return code + it }
            if (s.startsWith(word)) ohms(s.removePrefix(word))?.let { return code + it }
        }
        return ohms(s)
    }

    private fun ohms(text: String): String? {
        val unit = listOf("ohms", "ohm", "ω").firstOrNull { text.endsWith(it) }.orEmpty()
        var s = text.removeSuffix(unit)
        if (s.endsWith("kr") || s.endsWith("mr")) s = s.dropLast(1)
        // "r47" is 0.47 ohm.
        if (s.length > 1 && s[0] == 'r' && s[1] in '0'..'9') s = "0$s"
        // "m" means mega here: milliohm parts don't occur in pedals.
        return number(
            "ohm", s,
            mapOf("" to 1L, "r" to 1L, "k" to 1_000L, "m" to 1_000_000L, "meg" to 1_000_000L, "g" to 1_000_000_000L),
        )
    }

    /** In picofarads. A bare number is not accepted, because its unit is unknown. */
    private fun farads(text: String): String? =
        number("pf", microAsU(text).removeSuffix("f"), mapOf("p" to 1L, "n" to 1_000L, "u" to 1_000_000L))

    /** In nanohenries. "m" means milli here. */
    private fun henries(text: String): String? {
        val s = microAsU(text)
        val scales = mapOf("n" to 1L, "u" to 1_000L, "m" to 1_000_000L)
        return if (s.endsWith("h")) {
            number("nh", s.dropLast(1), scales + ("" to 1_000_000_000L))
        } else {
            number("nh", s, scales)
        }
    }

    /** The micro sign and the Greek letter mu look alike but are different characters. */
    private fun microAsU(s: String): String = s.replace('\u00B5', 'u').replace('\u03BC', 'u')

    private val numberPattern = Regex("([0-9.]*)([^0-9]*)([0-9]*)")

    /** Reads "4.7k" or "4k7": digits, a multiplier, then optional decimals. */
    private fun number(prefix: String, s: String, scales: Map<String, Long>): String? {
        val (head, unit, tail) = numberPattern.matchEntire(s)?.destructured ?: return null
        val scale = scales[unit] ?: return null
        val maxPoints = if (tail.isEmpty()) 1 else 0
        if (head.none { it != '.' } || head.count { it == '.' } > maxPoints || head.length + tail.length > 15) {
            return null
        }
        val n = BigDecimal(if (tail.isEmpty()) "0$head" else "$head.$tail") * BigDecimal(scale)
        return prefix + n.stripTrailingZeros().toPlainString()
    }
}
