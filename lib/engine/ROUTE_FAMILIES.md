# Route families

`RouteFamilySearch` is an alternative to the path walk in `AutoRouter`. A title opts in with
`AUTOROUTE_FAMILIES = true`. The constant is read with `const_defined?(..., false)`, so titles that inherit from an
opted-in title (e.g. 1817NA, 18USA, 18NewEnglandNorth) keep the path walk until they opt in themselves.

The search returns, for each train, every route that can be part of a best combination. `AutoRouter` then combines
them exactly as it combines the routes of the path walk.

## Terms

- **Leg**: one way of running track from a city to another city, including the towns it passes. Offboards count
  as cities.
- **Tail**: one way of running track from a city to a town where the route ends.
- **Family**: a sequence of cities, plus an optional tail at either end. A family stands for every route that
  picks one leg between each pair of neighbouring cities and one tail per tail end. Only families with at least one
  city tokened by the corporation are built, and each city sequence is built in one direction only.
- **Bound** of a family: an upper bound on the revenue of every route in it. It is the revenue of its cities plus
  the best towns and hex bonuses its legs and tails can reach, with towns capped by the train's town allowance, then
  scaled and offset by `auto_router_revenue_bound`.

## Search

1. **Legs**: collect the legs and tails from each connected city, one city per step.
2. **Families**: enumerate city sequences depth first, at most `FAMILY_STEP_NODES` visits per step, limited by
   `auto_router_family_limit`. Families are stored in buckets by bound; when a page reaches `FAMILY_PAGE_SIZE`, the
   lowest bucket is dropped and the search pages back for it later if a threshold reaches that low.
3. **Singles**: for each train, find the best single route, scanning families in descending bound and stopping
   once the bound is not above the best route found.
4. **Thresholds**: scan again with thresholds `LOWER_BOUND_FACTORS` × single, build a lower bound `L` for the best
   combination from the routes found, and compute for each train
   `needed = L - (sum of singles - own single) - auto_router_combination_bonus_bound`. A route below `needed`
   cannot be in a combination worth `L` or more, so it is not needed.
5. **Final**: collect every route at or above `needed` for each train.

Inside a family, legs are chosen best first and the choice stops as soon as the bound of the remaining choices falls
below the threshold. Every route is evaluated by `Engine::Route#revenue`, so all rules of the title apply. If a
route earns more than the bound of its family, the search raises `RouteFamilySearch::BoundExceeded` and
`AutoRouter` falls back to the path walk.

The search runs as a step machine (`start`, `step!`) so the browser can stay responsive; each `step!` does a bounded
amount of work.

## Hooks

All hooks live in `Game::Base` and default to the plain rules. A title only overrides what its `revenue_for`,
`check_distance` or route rules change. Each hook must return an upper bound: too high only costs time, too low loses
routes (and raises `BoundExceeded` when it is noticed).

| Hook | Returns |
| --- | --- |
| `auto_router_family_limit(train)` | `{ stops:, cities: }`, the most stops and cities per route, or `nil` to use the path walk for this corporation |
| `auto_router_revenue_bound(corporation, train, first, last)` | `{ multiplier:, bonus: }` applied to a family's sum, by its end cities |
| `auto_router_stop_bonus_bound(corporation, train, stop)` | most extra revenue a stop can add |
| `auto_router_hex_bonus_bound(corporation, train, hex)` | most extra revenue a hex on the route can add |
| `auto_router_town_allowance(train, cities)` | most towns that pay with this many cities, or `nil` for no limit beyond stops |
| `auto_router_combination_bonus_bound(corporation, trains)` | most a set of routes can earn above the sum of the routes run alone |
| `auto_router_blocked_city_bypasses` | how many cities tokened out by others a route may run through |
| `auto_router_city_blocked?(city, corporation)` | whether a city blocks the corporation |
