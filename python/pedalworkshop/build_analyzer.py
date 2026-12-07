# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Pedal Workshop Contributors
"""Build Analyzer: sorts projects into readiness tiers. Pure computation.

Port of ``BuildAnalyzer.analyze`` in the macOS app (WorkshopCore/Services).

Tiers, by number of missing parts:
    0        -> ready
    1..3     -> arna13
    4+       -> arna4plus

Optional rows and the enclosure never count as missing.
"""

from typing import Dict, List, NamedTuple, Optional, Union

from .models import (
    Component,
    Project,
    BOMItem,
    MissingPart,
    ProjectBuildStatus,
    BuildTiers,
    DashboardSummary,
)
from .part_value import PartKey, component_key, display_value, part_key

# Built or dropped projects are not waiting for parts.
FINISHED_STATUSES = ("complete", "archived")

# Where a row takes its parts from: one inventory part (its id) when the row is
# linked to it or it is the only match, else every part with this key.
_Source = Union[int, PartKey]


class _Need(NamedTuple):
    """The combined demand of all rows that share one source."""
    items: List[BOMItem]
    # Set when a row is linked, because the linked part is what gets bought.
    linked: Optional[Component]
    shortfall: int


def _countable(quantity: int) -> int:
    """Data files can be edited by hand; a negative number must not cancel real ones."""
    return min(max(quantity, 0), 1_000_000_000)


def _is_required(item: BOMItem) -> bool:
    return item.is_optional == 0 and item.category.strip().lower() != "enclosure"


class _StockIndex:
    """The inventory, with each part's key worked out once."""

    def __init__(self, components: List[Component]):
        self.by_id: Dict[int, Component] = {}
        self.key_by_id: Dict[int, PartKey] = {}
        self.ids_by_key: Dict[PartKey, List[int]] = {}
        for c in components:
            if c.id in self.by_id:
                continue
            key = component_key(c)
            self.by_id[c.id] = c
            self.key_by_id[c.id] = key
            self.ids_by_key.setdefault(key, []).append(c.id)

    def source(self, item: BOMItem) -> _Source:
        if item.component_id in self.by_id:
            return item.component_id
        key = part_key(item.category, item.value)
        ids = self.ids_by_key.get(key, [])
        return ids[0] if len(ids) == 1 else key

    def needs(self, items: List[BOMItem]) -> List[_Need]:
        """Rows for one exact part take from that part first. Rows that accept
        any matching part share what is left. Sorted, so lists don't shuffle.
        """
        groups: Dict[_Source, List[BOMItem]] = {}
        for item in items:
            groups.setdefault(self.source(item), []).append(item)
        demand = {source: sum(_countable(i.quantity) for i in rows)
                  for source, rows in groups.items()}

        def order(source: _Source):
            if isinstance(source, int):
                return self.key_by_id[source], source
            return source, -1

        needs = []
        for source in sorted(groups, key=order):
            rows = groups[source]
            linked = None
            if isinstance(source, int):
                available = _countable(self.by_id[source].quantity)
                if any(i.component_id == source for i in rows):
                    linked = self.by_id[source]
            else:
                available = sum(
                    max(0, _countable(self.by_id[cid].quantity) - demand.get(cid, 0))
                    for cid in self.ids_by_key.get(source, []))
            needs.append(_Need(rows, linked, max(0, demand[source] - available)))
        return needs


def analyze(
    projects: List[Project],
    bom_items: List[BOMItem],
    components: List[Component],
) -> BuildTiers:
    """Sort projects into tiers.

    Each project is judged alone against the whole inventory. Finished projects,
    and projects with no required parts listed, are in no tier.
    """
    stock = _StockIndex(components)
    bom_by_project: Dict[int, List[BOMItem]] = {}
    for item in bom_items:
        bom_by_project.setdefault(item.project_id, []).append(item)

    tiers = BuildTiers()
    for project in projects:
        bom = bom_by_project.get(project.id, [])
        required = [item for item in bom if _is_required(item)]
        if project.status in FINISHED_STATUSES or not required:
            continue

        missing = [
            MissingPart(
                bom_item_id=need.items[0].id,
                reference=need.items[0].reference,
                category=need.linked.category if need.linked else need.items[0].category,
                value=display_value(need.linked) if need.linked else need.items[0].value,
                shortfall=need.shortfall,
            )
            for need in stock.needs(required) if need.shortfall > 0
        ]
        if not missing:
            tier = tiers.ready
        elif len(missing) <= 3:
            tier = tiers.arna13
        else:
            tier = tiers.arna4plus
        tier.append(ProjectBuildStatus(
            project_id=project.id,
            project_name=project.name,
            effect_type=project.effect_type,
            status=project.status,
            bom_count=len(bom),
            missing_count=len(missing),
            missing_parts=missing,
        ))
    return tiers


def summary(
    components: List[Component],
    projects: List[Project],
    tiers: BuildTiers,
) -> DashboardSummary:
    """Derive a flat DashboardSummary from already-computed tiers."""
    total = sum(_countable(c.quantity) for c in components)
    low_stock = sum(1 for c in components if c.is_low_stock)
    active_statuses = {"prototype", "production"}
    active = sum(1 for p in projects if p.status in active_statuses)
    return DashboardSummary(
        total_components=total,
        total_unique_parts=len(components),
        total_projects=len(projects),
        active_builds=active,
        low_stock_count=low_stock,
        ready_count=len(tiers.ready),
        arna13_count=len(tiers.arna13),
        arna4plus_count=len(tiers.arna4plus),
    )
