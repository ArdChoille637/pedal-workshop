// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
//
// BuildAnalyzer: sorts projects into readiness tiers. Port of
// BuildAnalyzer.analyze in the macOS app's WorkshopCore. In-memory only.

package com.pedalworkshop.domain

import com.pedalworkshop.data.BOMItem
import com.pedalworkshop.data.Component
import com.pedalworkshop.data.Project

object BuildAnalyzer {

    /** Built or dropped projects are not waiting for parts. */
    private val finishedStatuses = setOf("complete", "archived")

    /** Optional rows and the enclosure never hold up a build. */
    private fun isRequired(item: BOMItem): Boolean =
        item.isOptional == 0 && item.category.trim().lowercase() != "enclosure"

    /**
     * Sorts projects into tiers. Each project is judged alone against the whole
     * inventory. Finished projects, and projects with no required parts listed,
     * are in no tier.
     */
    fun analyze(
        projects: List<Project>,
        bomItems: List<BOMItem>,
        components: List<Component>,
    ): BuildTiers {
        val stock = StockIndex(components)
        val bomByProject = bomItems.groupBy { it.projectId }

        val statuses = projects.filter { it.status !in finishedStatuses }.mapNotNull { project ->
            val bom = bomByProject[project.id].orEmpty()
            val required = bom.filter(::isRequired)
            if (required.isEmpty()) return@mapNotNull null

            val missing = stock.needs(required).filter { it.shortfall > 0 }.map { need ->
                val first = need.items.first()
                MissingPart(
                    bomItemId = first.id,
                    reference = first.reference,
                    category = need.linked?.category ?: first.category,
                    value = need.linked?.displayValue ?: first.value,
                    shortfall = need.shortfall,
                )
            }
            ProjectBuildStatus(
                projectId = project.id,
                projectName = project.name,
                effectType = project.effectType,
                status = project.status,
                bomCount = bom.size,
                missingCount = missing.size,
                missingParts = missing,
            )
        }
        val byTier = statuses.groupBy { it.tier }
        return BuildTiers(
            ready = byTier[BuildTier.READY].orEmpty(),
            arna13 = byTier[BuildTier.ARNA_13].orEmpty(),
            arna4Plus = byTier[BuildTier.ARNA_4_PLUS].orEmpty(),
        )
    }

    /** Derive the flat dashboard summary from already-computed tiers. */
    fun summary(
        components: List<Component>,
        projects: List<Project>,
        tiers: BuildTiers,
    ): DashboardSummary {
        val total = components.sumOf { countable(it.quantity) }
        val lowStock = components.count { it.isLowStock }
        val activeStatuses = setOf("prototype", "production")
        val active = projects.count { it.status in activeStatuses }
        return DashboardSummary(
            totalComponents = total,
            totalUniqueParts = components.size,
            totalProjects = projects.size,
            activeBuilds = active,
            lowStockCount = lowStock,
            readyToBuild = tiers.ready.size,
            arna13 = tiers.arna13.size,
            arna4Plus = tiers.arna4Plus.size,
        )
    }
}

/**
 * Data files can be edited by hand. Limiting each quantity keeps negative
 * numbers from cancelling real ones, and Long keeps sums from overflowing.
 */
private fun countable(quantity: Int): Long = quantity.coerceIn(0, 1_000_000_000).toLong()

/** Where a parts-list row takes its parts from. */
private sealed interface StockSource {
    /** One inventory part: the row is linked to it, or it is the only match. */
    data class Part(val id: Int) : StockSource

    /** Every inventory part with this key (possibly none). */
    data class Matching(val key: PartKey) : StockSource
}

/** The combined demand of all rows that share one source. */
private class Need(
    val items: List<BOMItem>,
    /** Set when a row is linked, because the linked part is what gets bought. */
    val linked: Component?,
    val shortfall: Long,
)

/** The inventory, with each part's key worked out once. */
private class StockIndex(components: List<Component>) {
    private val parts = components.distinctBy { it.id }
    private val byId = parts.associateBy { it.id }
    private val keyById = parts.associate { it.id to it.partKey }
    private val idsByKey = parts.map { it.id }.groupBy { keyById.getValue(it) }

    private fun source(item: BOMItem): StockSource {
        val link = item.componentId
        if (link != null && link in byId) return StockSource.Part(link)
        val key = partKey(item.category, item.value)
        val onlyMatch = idsByKey[key]?.singleOrNull()
        return if (onlyMatch != null) StockSource.Part(onlyMatch) else StockSource.Matching(key)
    }

    /**
     * Rows for one exact part take from that part first. Rows that accept any
     * matching part share what is left. Sorted, so lists don't shuffle.
     */
    fun needs(items: List<BOMItem>): List<Need> {
        val groups = items.groupBy(::source)
        val demand = groups.mapValues { (_, rows) -> rows.sumOf { countable(it.quantity) } }

        fun key(source: StockSource): PartKey = when (source) {
            is StockSource.Part -> keyById.getValue(source.id)
            is StockSource.Matching -> source.key
        }
        val order = compareBy<StockSource>(
            { key(it).category },
            { key(it).value },
            { (it as? StockSource.Part)?.id ?: -1 },
        )

        return groups.keys.sortedWith(order).map { source ->
            val rows = groups.getValue(source)
            var linked: Component? = null
            val available = when (source) {
                is StockSource.Part -> {
                    val part = byId.getValue(source.id)
                    if (rows.any { it.componentId == source.id }) linked = part
                    countable(part.quantity)
                }
                is StockSource.Matching -> idsByKey[source.key].orEmpty().sumOf { id ->
                    val claimed = demand[StockSource.Part(id)] ?: 0L
                    (countable(byId.getValue(id).quantity) - claimed).coerceAtLeast(0L)
                }
            }
            Need(rows, linked, (demand.getValue(source) - available).coerceAtLeast(0L))
        }
    }
}
